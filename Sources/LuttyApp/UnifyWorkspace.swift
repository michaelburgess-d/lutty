import AppKit
@preconcurrency import AVFoundation
import CoreImage
import LuttyCore
import LuttyFoundation
import Observation
import SwiftUI
import LuttyUnify
import LuttyProject
import LuttyWorkflow
import os

/// Isolated high-frequency playback clock and draft-render progress for `UnifyWorkspace`
/// (mirroring `Workspace`'s `PlaybackPosition`).
///
/// Updates at 15 Hz while the reel plays and on every draft-render progress callback. Keeping `inspectTime`,
/// `draftDuration`, and `draftRenderFraction` on an `@Observable` store prevents `UnifyWorkspace.objectWillChange` from invalidating
/// `UnifyPanel`, every `UnifyStoryboardTile`, and `MediaSelector.UnifyChanges` 15×/sec.
@MainActor @Observable
final class UnifyPlaybackClock {
    var inspectTime: Double = 0.0
    var draftDuration: Double = 0.0
    var draftRenderFraction: Double?
}

/// The Unify tab: an ordered selection of photos and videos, the options that shape the reel,
/// the storyboard planned from them, preview stills, live playback, a full-quality preview movie and background exports.
///
/// Play is live: `UnifyLivePlayer` draws the reel from its shots with the export's renderer. The "draft" is the
/// full-quality preview, a movie made only when asked for. While it is current, Play plays that instead.
@MainActor
final class UnifyWorkspace: ObservableObject {
    enum Status: Equatable {
        case empty
        case analyzing(done: Int, total: Int)
        case planning
        case ready
        case failed(String)
    }

    enum Draft: Equatable {
        case none
        case rendering(Double)
        case ready
        case failed(String)
    }

    struct Export: Identifiable, Equatable {
        enum State: Equatable {
            case preparing, rendering, completed, cancelled
            case failed(String)

            var isActive: Bool { self == .preparing || self == .rendering }
        }

        let id: UUID
        let job: UUID
        let destination: URL
        var state = State.preparing
        var fraction = 0.0
        var summary: String?
        /// Where the finished movie was saved when that differs from `destination`, and why.
        var savedTo: URL?
        var notice: String?
        /// For a failed export: an item that may remain on disk and needs the user's attention.
        var remaining: URL?
        /// Quick delivery inspection result for the published movie.
        var delivery: DeliveredFile?

        /// What this export does, in the words of its failure. Two reels exported to different files are two actions, so
        /// one that works says nothing about the other.
        var action: String { "export ‘\(destination.lastPathComponent)’" }

        /// The file the finished movie is in.
        var output: URL { savedTo ?? destination }
    }

    /// One source as it was when a plan was made: a fingerprint of its grade and of the file on disk, so editing the
    /// grade or replacing the file at the same path makes a new source.
    struct Source: Hashable, Sendable {
        let url: URL
        let fingerprint: Data
    }

    /// What a plan, draft or export depends on. Two equal signatures give the same movie.
    struct Signature: Equatable {
        let keys: [Source]
        let options: UnifyOptions
        /// The soundtrack file's identity, size and modification time; nil without a soundtrack.
        let soundtrack: Data?
        let cameraClocks: CameraClocks
    }

    /// Everything a plan was made from. Item indices in the plan refer to `sources` (healthy files only).
    struct Prepared {
        let sources: [UnifySource]
        let keys: [Source]
        /// Index into `selection` for each healthy item in `sources`/`keys`/`items`.
        let healthyIndices: [Int]
        /// All selected source keys (including any isolated read failures) so signatures match `Snapshot.signature`.
        let snapshotKeys: [Source]
        /// As planned. A short reel's length is settled here, once its shots are measured.
        let options: UnifyOptions
        /// What was asked for.
        let signature: Signature
        let items: [UnifyItem]
        let soundtrack: UnifySoundtrack?
        let plan: UnifyPlan
        /// Per-file analysis errors isolated into this plan (UX-292).
        let failedIssues: [URL: String]
    }

    private struct Snapshot {
        let sources: [UnifySource]
        let keys: [Source]
        let options: UnifyOptions
        let soundtrackStamp: Data?
        let cameraClocks: CameraClocks

        var signature: Signature { Signature(keys: keys, options: options, soundtrack: soundtrackStamp, cameraClocks: cameraClocks) }
    }

    /// A soundtrack's analysis and the file it was made from.
    private struct AnalyzedSoundtrack {
        let stamp: Data
        let soundtrack: UnifySoundtrack
    }

    @Published private(set) var selection: [URL] = [] {
        didSet {
            if selection != oldValue {
                clearHoverPreview()
                if oldValue.isEmpty, !selection.isEmpty, !didAutoRevealAfterFirstAdd {
                    didAutoRevealAfterFirstAdd = true
                }
                if offersCanvasChoice, !selection.isEmpty { offersCanvasChoice = false }
                if selection.isEmpty {
                    editForMePool = nil
                    editForMeCandidates = []
                    swapCycle = nil
                }
                reelChanged()
                recordCommit(UnifyCommit(files: oldValue, options: options))
            }
        }
    }
    @Published var options = UnifyOptions() {
        didSet {
            guard options != oldValue else { return }
            if !applyingCommit {
                // A new pace sets every shot that isn't kept again, in the same step.
                var paced = options
                paced.releaseShots(ifPacingChangedFrom: oldValue)
                if paced != options {
                    applyingCommit = true
                    options = paced
                    applyingCommit = false
                }
            }
            clearHoverPreview()
            reelChanged()
            recordCommit(UnifyCommit(files: selection, options: oldValue))
            scheduleRefresh()
        }
    }
    @Published private(set) var status = Status.empty
    /// True from the moment a refresh is scheduled (including the 160 ms debounce) until planning settles or fails.
    @Published private(set) var pendingRefresh = false
    @Published private(set) var prepared: Prepared? {
        didSet {
            let nextDuration = prepared?.plan.duration ?? 0
            if playbackClock.draftDuration != nextDuration {
                playbackClock.draftDuration = nextDuration
            }
        }
    }
    @Published private(set) var thumbnails: [Int: CGImage] = [:]
    @Published private(set) var inspectedSegment: Int?
    let playbackClock = UnifyPlaybackClock()
    private(set) var inspectTime: Double {
        get { playbackClock.inspectTime }
        set {
            if playbackClock.inspectTime != newValue {
                playbackClock.inspectTime = newValue
            }
        }
    }
    /// The last frame rendered for the storyboard. It stays on screen while a new storyboard is
    /// prepared or when planning fails, rather than giving way to a spinner.
    @Published private(set) var still: CGImage?
    /// Why the storyboard frame could not be rendered, when it could not.
    @Published private(set) var stillError: String?
    /// Non-committing hover preview of a template tile (UXP-13); never touches undo history or Automation.
    @Published private(set) var hoveredTemplate: UnifyStyle?
    @Published private(set) var hoverPreviewStill: CGImage?
    /// Flips true once per session when the first file is added, revealing Reel and Template once (O-1).
    private(set) var didAutoRevealAfterFirstAdd = false
    /// Signature of an orientation-mismatch suggestion the user dismissed in the storyboard header.
    @Published private var dismissedOrientationMismatchKey: String?
    /// The shape chosen in Style & Send. No other is suggested while the reel has it.
    var settledCanvas: UnifyOptions.Canvas?
    /// This Reel project was started empty since it was opened.
    private var startedEmpty = false
    /// The empty reel offers its shape. True for a new project until something is in it, and again if that is undone.
    @Published private(set) var offersCanvasChoice = false
    @Published private(set) var draft = Draft.none
    /// Live playback is on screen: playing, or paused until a sharp still replaces its last picture.
    @Published private(set) var showsLive = false
    /// Live playback is waiting for its first pictures or for sound.
    @Published private(set) var liveIsPreparing = false
    /// Drawing can't keep up, so live playback is leaving pictures out.
    @Published private(set) var liveSkipsFrames = false
    /// Play was pressed while the reel was still being worked out. It starts when that is done.
    @Published private(set) var playsWhenPlanned = false
    /// Why live playback stopped by itself.
    @Published private(set) var playbackError: String?
    /// The Reel or its export preview is on screen.
    private(set) var isOnScreen = false {
        didSet {
            guard isOnScreen != oldValue else { return }
            if isOnScreen { scheduleIdlePreview() } else { stopIdlePreview() }
        }
    }
    /// Showing the frame instead of the draft also stops the draft's sound. Switching between them keeps the time.
    @Published var showsDraft = false {
        didSet {
            guard showsDraft != oldValue else { return }
            // Choosing Frame or Draft is deliberate navigation: the next Play starts from what is shown.
            playbackPosition.navigate()
            if showsDraft {
                leaveLive()
                seekPlayer(to: inspectTime)
            } else {
                stopReverseShuttle()
                player.pause()
                playing = livePlays
                renderStill()
            }
        }
    }
    /// Whether the reel is playing, live or from the draft, or about to.
    @Published private(set) var playing = false
    /// Active playback speed for draft playback (and shuttle). Positive forward speeds follow `PlaybackRates.forward`.
    @Published var playbackRate: Double = 1.0 {
        didSet {
            guard playbackRate != oldValue else { return }
            guard playbackRate.isFinite, abs(playbackRate) > 0.001 else {
                playbackRate = 1.0
                return
            }
            if livePlays {
                if playbackRate > 0 { liveIfLoaded?.rate = playbackRate } else { pausePlayback() }
            } else if showsDraft, draftIsCurrent, playing {
                applyActivePlaybackRate(playbackRate)
            }
        }
    }
    /// When enabled, playback starts again from 0 at the end.
    @Published var loopEnabled = false {
        didSet { liveIfLoaded?.loops = loopEnabled }
    }
    /// Whether the draft last stopped by reaching its end, so the next Play starts from the beginning.
    private(set) var playbackPosition = UnifyPlaybackPosition()
    @Published private(set) var exports: [Export] = []
    /// Selected files that could not be read or rendered, with the reason. Each can be retried or removed.
    @Published private(set) var issues: [URL: String] = [:]
    /// Why the soundtrack could not be used, when planning failed because of it.
    @Published private(set) var soundtrackIssue: String?
    /// Planning failed after a good storyboard: the storyboard shown is out of date and cannot be played or exported.
    @Published private(set) var isStale = false
    /// True while Edit for Me is measuring candidates and assembling a first cut.
    @Published private(set) var isEditingForMe = false
    /// Live progress while Edit for Me finds Moments for clips that do not have them yet.
    @Published private(set) var editForMeProgress: UnifyEditProgress?
    /// True while Swap Shot is measuring uncached pool candidates off the main actor.
    @Published private(set) var isSwappingShot = false
    /// What to tell the person about the last Edit for Me run, such as too little material. The next change clears it.
    @Published private(set) var editForMeNotice: String?

    var plan: UnifyPlan? { prepared?.plan }
    let player = AVPlayer()

    var onSharedReel: (([UnifySource], UnifyOptions, URL) -> Void)?
    /// Supplies each file's current grade and a fingerprint that changes with its saved edits.
    var grades: (([URL]) -> [(grade: Grade, fingerprint: Data)])?
    /// Supplies the saved Moments the project already has for a clip.
    var clipMoments: ((URL) -> ClipMoments)?
    /// Supplies the marks, stars and Moments the project has for Edit for Me, once each file's input is known.
    var editForMeEvidence: (@MainActor ([URL]) async -> [String: UnifyEditEvidence])?
    /// Supplies the active project's camera clock corrections for Date ordering.
    var cameraClocks: (() -> CameraClocks)?
    /// Told about each committed change to the selection, order or options, for Automation recording: the state
    /// before and after, its label, and whether it may join the previous change (a slider drag). Undo and redo are
    /// not reported, as editor undo is not recorded either.
    var onCommit: ((_ before: UnifyCommit, _ after: UnifyCommit, _ label: String, _ coalesces: Bool) -> Void)?
    /// Told after every committed change to the selection or options (including Undo, Redo, and replayed
    /// recipes), so the active project can debounce-save `unify.json`. Never fired while loading or
    /// resetting project state (`loadFromProject(_:)`, `resetForProjectSwitch()`).
    var onStateChanged: (() -> Void)?
    /// Told when an export fails or works, so the workspace can say so while the inspector is hidden.
    var onFailure: ((FailureText) -> Void)?
    var onSuccess: ((_ doing: String) -> Void)?
    /// Told when a failure shows somewhere better than the status bar. It still counts as failed in Activity.
    var onFailureShown: ((_ doing: String) -> Void)?
    /// Whether the export's result is on screen, beside the button that starts it. A failure is told there, or in the
    /// status bar when it isn't, never in both.
    var showsExportResult: (() -> Bool)?
    private var screens = 0
    /// Whether the person allows previews to be prepared while idle, and whether anything else is exporting.
    var idlePreviewConditions: (() -> (isOn: Bool, isExporting: Bool))?
    /// Notifies guided tutorials when playback or a full-quality preview begins from the unified transport.
    var onDraftPlay: (() -> Void)?
    /// Notifies guided tutorials when shots are reordered, transitions are resized on the timeline, or clip audio is muted.
    var onReorder: (() -> Void)?
    var onTransitionChanged: (() -> Void)?
    var onAudioChanged: (() -> Void)?

    private let jobs: BackgroundJobs
    /// Only the project's own reel has a storyboard to draw.
    private let isProjectReel: Bool
    private let engine = GradeEngine()
    /// Analysis by file and grade revision, including each clip's audio activity envelope. Pruned after each plan
    /// to the selected revisions plus a few recent ones, so undoing an edit does not analyse again.
    private var items: [Source: UnifyItem] = [:]
    /// The camera clock offsets under which `items` were measured, so any clock change drops stale dates even if
    /// `cameraClocksChanged()` was not called directly (e.g. Style & Send's short Reel).
    private var cachedCameraClocks = CameraClocks()
    /// Cached keys for which speech measurement has already been attempted (including failures),
    /// so ducking does not re-measure clips forever when speech cannot be measured.
    private var speechMeasuredKeys: Set<Source> = []
    /// Cached keys whose Moment cache has already been checked since the tab appeared, so Highlights
    /// picks up newly cached Moments without re-checking on every slider change.
    private var knownMomentsCheckedKeys: Set<Source> = []
    /// When each analysis was last used, for pruning.
    private var itemUse: [Source: UInt64] = [:]
    private var useClock: UInt64 = 0
    private var soundtracks: [URL: AnalyzedSoundtrack] = [:]
    /// The soundtrack file last checked as mixable, so an unchanged file is not checked on every plan.
    private var validatedSoundtrack: (url: URL, stamp: Data)?
    private var thumbnailCache: [Data: CGImage] = [:]
    /// The Unify tab's own undo and redo: committed selections and options. Grades have their own history.
    private var history = UnifyHistory()
    /// Set while undo, redo or a replayed commit changes the selection and options, so they are not recorded again.
    private var applyingCommit = false
    /// Stashed user reel while a guided Unify tutorial runs (`UX-287`). Restored without touching undo or Automation.
    private var stashedTutorialReel: (selection: [URL], options: UnifyOptions, history: UnifyHistory)?
    var hasStashedTutorialReel: Bool { stashedTutorialReel != nil }
    /// Older grade revisions kept per selected file, and analyses kept for files no longer selected.
    private static let retainedRevisions = 2
    private static let retainedUnselected = 24
    private static let retainedSoundtracks = 3
    private let teardownBag = KeyedTaskBag()
    private var refreshTask: Task<Void, Never>? {
        didSet { teardownBag.track("refresh", task: refreshTask) }
    }
    private var thumbnailTask: Task<Void, Never>? {
        didSet { teardownBag.track("thumbnail", task: thumbnailTask) }
    }
    private var stillTask: Task<Void, Never>? {
        didSet { teardownBag.track("still", task: stillTask) }
    }
    private var hoverPreviewTask: Task<Void, Never>? {
        didSet { teardownBag.track("hoverPreview", task: hoverPreviewTask) }
    }
    private var draftTask: Task<Void, Never>? {
        didSet { teardownBag.track("draft", task: draftTask) }
    }
    private var reverseShuttleTask: Task<Void, Never>? {
        didSet { teardownBag.track("reverseShuttle", task: reverseShuttleTask) }
    }
    private var idlePreviewTask: Task<Void, Never>? {
        didSet { teardownBag.track("idlePreview", task: idlePreviewTask) }
    }
    private var scrubResumeTask: Task<Void, Never>? {
        didSet { teardownBag.track("scrubResume", task: scrubResumeTask) }
    }
    private var editForMeTask: Task<Void, Never>? {
        didSet { teardownBag.track("editForMe", task: editForMeTask) }
    }
    private var swapTask: Task<Void, Never>? {
        didSet { teardownBag.track("swapShot", task: swapTask) }
    }
    /// The files the last Edit for Me chose from, so that another run can use those it left out.
    private var editForMePool: [URL]?
    /// Measured candidates from the last Edit for Me or Swap Shot run, for instant cycling.
    private var editForMeCandidates: [UnifyEditCandidate] = []
    /// Active Swap Shot cycle so pressing Swap Shot again moves on to the next choice and comes round to the first.
    private var swapCycle: SwapCycle?
    /// Segment to keep selected after the next replan (used by Swap Shot and Duplicate Shot).
    private var pendingInspectedSegment: Int?
    private static let editForMeAction = "edit the reel"
    private static let swapShotAction = "swap the shot"
    private static let editForMeStopped = "Edit for Me stopped because the reel changed."

    private struct SwapCycle {
        let slotIndex: Int
        var choices: [UnifyShotAlternative]
        var currentIndex: Int
        var committedState: UnifyCommit
    }
    /// Raised by every change to the reel, its Undo and Redo included. Edit for Me only writes over the reel it read.
    private var reelGeneration = 0
    /// Set while the first media gives the reel its shape, which isn't a change anyone made.
    private var settlingShape = false
    /// Plays the reel from its shots. Made when first needed, as it opens the sound output.
    private(set) var liveIfLoaded: UnifyLivePlayer?
    /// `prepared` as live playback renders it.
    private var preparedLiveReel: UnifyLiveReel?
    /// The last good storyboard, for keeping someone's place while the next one is made.
    private var lastPlan: UnifyPlan?
    private var draftJob: UUID?
    /// The preview's row in Activity.
    private var draftRow: UUID?
    /// The storyboard the draft was rendered from.
    private var draftPlan: UnifyPlan?
    /// The reel changed while its draft was playing. The draft plays on until live playback takes over.
    private var draftPlaysOut = false
    /// The draft job that plays when it finishes. Pausing or leaving Unify withdraws it.
    private var autoplay = PendingAutoplay()
    /// The draft on screen, confirmed by identity; only that exact file is ever deleted.
    private var currentDraft: UnifyDraftStore.Draft?
    private var draftSignature: Signature?
    private var exportTimes: [UUID: ExportTimeEstimate] = [:]
    private var exportTasks: [UUID: Task<Void, Never>] = [:] {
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
    /// Observers passed to `chooseExportDestination`, by export id, until the export ends.
    private var exportObservers: [UUID: ExportObserver] = [:]
    /// Draft renders by job until they finish, including discarded ones still removing their files.
    private var draftTasks: [UUID: Task<Void, Never>] = [:] {
        didSet {
            let handles = Array(draftTasks.values)
            if handles.isEmpty {
                teardownBag.removeCleanup("draftTasks")
            } else {
                teardownBag.storeCleanup("draftTasks") {
                    for task in handles { task.cancel() }
                }
            }
        }
    }
    /// A still render is under way, so the frame on screen may be for an earlier time or storyboard.
    private var stillPending = false
    /// Every storyboard poster has been rendered or has failed.
    private var thumbnailsSettled = false
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    /// This app instance's private draft folder, created with the first draft. Other running instances keep
    /// their own folders, locked for as long as they run.
    private var draftStore: UnifyDraftStore?
    private lazy var photosSaver = PhotosWorkspace()
    /// The Unify tab's model once it has been created, so quitting can describe its work without creating it.
    private(set) static weak var loaded: UnifyWorkspace?

    /// `isProjectReel` is false for the short reel that Style & Send makes beside the project's own.
    init(jobs: BackgroundJobs, isProjectReel: Bool = true) {
        self.jobs = jobs
        self.isProjectReel = isProjectReel
        // Drafts recorded by instances that have exited, never those of a running instance.
        Task.detached(priority: .utility) { UnifyDraftStore.removeAbandoned() }
        if isProjectReel { Self.loaded = self }
        // The player reports time jumps and every start and stop through this observer as well as playback progress.
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15), queue: .main) {
            [weak self] time in
            MainActor.assumeIsolated { self?.playerDidTick(time) }
        }
        teardownBag.storeTimeObserver("timeObserver", token: timeObserver, on: player)
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                             object: nil, queue: .main) { [weak self] note in
            // Other players post this too; only the draft's item counts.
            let sender = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let sender, let item = self.player.currentItem, ObjectIdentifier(item) == sender else { return }
                self.draftDidPlayToEnd()
            }
        }
        teardownBag.storeNotificationObserver("endObserver", token: endObserver)
    }

    deinit {
        teardownBag.cancelAll()
    }

    // MARK: Selection

    func contains(_ url: URL) -> Bool { selection.contains(url) }

    func position(of url: URL) -> Int? { selection.firstIndex(of: url).map { $0 + 1 } }

    func toggle(_ url: URL) {
        guard !VirtualCopyKey.isCopy(url.path) else { return }
        if contains(url) { remove(url) } else { add([url]) }
    }

    func add(_ urls: [URL]) {
        // A Reel plays files with their own edits, not virtual copies.
        let new = urls.filter { !selection.contains($0) && !VirtualCopyKey.isCopy($0.path) }
        guard !new.isEmpty else { return }
        let previous = commit
        let normalized = previous.appending(new)
        applyingCommit = true
        selection = normalized.files
        if normalized.options != options { options = normalized.options }
        applyingCommit = false
        if var pool = editForMePool {
            let existing = Set(pool.map { $0.standardizedFileURL.path })
            pool += new.filter { !existing.contains($0.standardizedFileURL.path) }
            editForMePool = pool
        }
        recordCommit(previous)
        scheduleRefresh()
    }

    func remove(_ url: URL) {
        remove([url])
    }

    /// Remove several files at once, such as every selected file outside the current folder.
    func remove(_ urls: [URL]) {
        let removedPaths = Set(urls.map(\.standardizedFileURL.path))
        guard selection.contains(where: { removedPaths.contains($0.standardizedFileURL.path) }) else { return }
        let previous = commit
        let normalized = previous.removing(paths: removedPaths)
        applyingCommit = true
        selection = normalized.files
        if normalized.options != options { options = normalized.options }
        applyingCommit = false
        issues = issues.filter { !removedPaths.contains($0.key.standardizedFileURL.path) }
        editForMePool?.removeAll { removedPaths.contains($0.standardizedFileURL.path) }
        editForMeCandidates.removeAll { removedPaths.contains($0.item.url.standardizedFileURL.path) }
        recordCommit(previous)
        scheduleRefresh()
    }

    /// Removes only the single shot at `segmentIndex`, leaving any other shots from the same recording intact.
    func removeShot(atSegmentIndex segmentIndex: Int) {
        guard let selIndex = selectionIndex(forSegmentIndex: segmentIndex) else { return }
        let removedURL = selection[selIndex]
        let previous = commit
        let normalized = previous.removingShot(at: selIndex)
        applyingCommit = true
        selection = normalized.files
        if normalized.options != options { options = normalized.options }
        applyingCommit = false
        if !selection.contains(where: { $0.standardizedFileURL.path == removedURL.standardizedFileURL.path }) {
            issues[removedURL] = nil
            editForMePool?.removeAll { $0.standardizedFileURL.path == removedURL.standardizedFileURL.path }
            editForMeCandidates.removeAll { $0.item.url.standardizedFileURL.path == removedURL.standardizedFileURL.path }
        }
        recordCommit(previous)
        scheduleRefresh()
    }

    func clear() {
        guard !selection.isEmpty else { return }
        let previous = commit
        applyingCommit = true
        selection = []
        if !options.shots.isEmpty || options.shotIDs != nil {
            var nextOptions = options
            nextOptions.shots = [:]
            nextOptions.shotIDs = nil
            options = nextOptions
        }
        applyingCommit = false
        issues = [:]
        recordCommit(previous)
        scheduleRefresh()
    }

    /// Move the shot at `from` in `selection` to `to`, keeping its shot ID and settings attached to it.
    func moveShot(atSelectionIndex from: Int, toSelectionIndex to: Int) {
        guard selection.indices.contains(from), selection.indices.contains(to), from != to else { return }
        let previous = commit
        let normalized = previous.movingShot(from: from, to: to)
        applyingCommit = true
        selection = normalized.files
        if normalized.options != options { options = normalized.options }
        applyingCommit = false
        recordCommit(previous)
        scheduleRefresh()
        onReorder?()
    }

    /// Move `url` into `target`'s place, as a drop onto `target` does: dragged later it lands just after `target`,
    /// dragged earlier just before it, so a drop on the next or last source always moves it.
    func move(_ url: URL, onto target: URL) {
        guard url != target, let from = selection.firstIndex(of: url), let to = selection.firstIndex(of: target) else { return }
        moveShot(atSelectionIndex: from, toSelectionIndex: to)
    }

    /// Move `url` to sit just before `target`, or to the end when `target` is nil.
    func move(_ url: URL, before target: URL?) {
        guard url != target, let from = selection.firstIndex(of: url) else { return }
        var reordered = selection
        reordered.remove(at: from)
        let to = target.flatMap { reordered.firstIndex(of: $0) } ?? reordered.endIndex
        let finalIndex = min(to, selection.count - 1)
        moveShot(atSelectionIndex: from, toSelectionIndex: finalIndex)
    }

    func move(_ url: URL, by offset: Int) {
        guard let from = selection.firstIndex(of: url) else { return }
        let to = min(max(0, from + offset), selection.count - 1)
        moveShot(atSelectionIndex: from, toSelectionIndex: to)
    }

    func moveSegment(_ segmentIndex: Int, by offset: Int) {
        guard let from = selectionIndex(forSegmentIndex: segmentIndex) else { return }
        let to = min(max(0, from + offset), selection.count - 1)
        moveShot(atSelectionIndex: from, toSelectionIndex: to)
    }

    func moveSegmentToEnd(_ segmentIndex: Int) {
        guard let from = selectionIndex(forSegmentIndex: segmentIndex), !selection.isEmpty else { return }
        moveShot(atSelectionIndex: from, toSelectionIndex: selection.count - 1)
    }

    private var distinctSelection: [URL] {
        var seen: Set<String> = []
        return selection.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    var stillCount: Int { distinctSelection.count(where: GradeEngine.isStill) }
    var videoCount: Int { distinctSelection.count(where: GradeEngine.isVideo) }

    // MARK: Options

    /// Choose a template and return its pacing, transitions, motion, target length and file audio to the template's recipe.
    /// A Before / After or Beat Sync choice the user made explicitly is kept until they reset it, unless the chosen
    /// template is that feature, since choosing the Before / After or Beat Sync template asks for it.
    /// The rules are shared with replayed workflows: `UnifyOptions.choosing(_:)`.
    func choose(_ style: UnifyStyle) {
        clearHoverPreview()
        options = options.choosing(style)
    }

    /// Return every template-driven option, including Grading, Before / After, Beat Sync and file audio,
    /// to the current template's recipe.
    func useStyleDefaults() {
        options = options.withStyleDefaults()
    }

    var usesStyleDefaults: Bool { !options.hasTemplateOverrides }

    /// Plain-English summary of every setting that currently differs from the active template's defaults (O-21).
    var templateOverrideDescriptions: [String] { options.templateOverrideSummaries }

    var templateOverrideSummary: String? {
        let parts = options.templateOverrideSummaries
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Transient hover preview for a template tile (UXP-13). Never commits to undo history or Automation.
    func previewHoveredTemplate(_ style: UnifyStyle?) {
        guard hoveredTemplate != style else { return }
        hoveredTemplate = style
        hoverPreviewTask?.cancel()
        hoverPreviewTask = nil
        guard let style, style != options.style else {
            hoverPreviewStill = nil
            return
        }
        guard let prepared, !isStale else {
            hoverPreviewStill = nil
            return
        }
        let previewOptions = options.choosing(style)
        let time = inspectTime
        let engine = engine
        hoverPreviewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            do {
                let previewPlan = try await Self.makePlan(prepared.items, options: previewOptions,
                                                          soundtrack: prepared.soundtrack).1
                guard !Task.isCancelled else { return }
                let clampedTime = min(max(0, time), max(0, previewPlan.duration - 1 / Double(previewPlan.fps)))
                let image = try await Self.frame(prepared.sources, previewPlan, previewOptions,
                                                 at: clampedTime, longEdge: 1200, engine: engine)
                guard !Task.isCancelled, let self, self.hoveredTemplate == style else { return }
                if let image { self.hoverPreviewStill = image }
            } catch {
                // Transient hover preview fails silently without disturbing committed storyboard state.
            }
        }
    }

    func clearHoverPreview() {
        hoverPreviewTask?.cancel()
        hoverPreviewTask = nil
        hoveredTemplate = nil
        hoverPreviewStill = nil
    }

    /// Whether the storyboard is currently queued for refresh, analysing sources, or planning an update.
    var isUpdating: Bool {
        if pendingRefresh { return true }
        switch status {
        case .analyzing, .planning: return true
        default: return false
        }
    }

    /// Details of the currently selected photo or video shot, for the inspector and timeline tools.
    struct InspectedShotDetails: Equatable {
        let segmentIndex: Int
        let shotNumber: Int
        let url: URL
        let kind: UnifyPlan.Segment.Kind
        let duration: Double
        let sourceStart: Double?
        let sourceDuration: Double?
        let reason: String?
    }

    var inspectedShotDetails: InspectedShotDetails? {
        guard let plan, let index = inspectedSegment, plan.segments.indices.contains(index) else { return nil }
        let segment = plan.segments[index]
        guard segment.kind == .photo || segment.kind == .clip,
              let url = sourceURL(forSegmentIndex: index),
              let shotNumber = UnifyFormat.shotNumber(for: segment, in: plan.segments) else { return nil }
        return InspectedShotDetails(
            segmentIndex: index,
            shotNumber: shotNumber,
            url: url,
            kind: segment.kind,
            duration: segment.duration,
            sourceStart: segment.sourceStart,
            sourceDuration: segment.sourceDuration,
            reason: segment.reason ?? shotID(forSegmentIndex: index).flatMap { options.shotSettings(forID: $0)?.reason }
        )
    }

    /// How many shots currently in the reel are pinned (Kept).
    var keptShotCount: Int {
        selection.indices.count(where: { options.shotSettings(at: $0, for: selection[$0])?.kept == true })
    }

    func isKept(_ url: URL) -> Bool {
        options.hasKeptShot(for: url, in: selection)
    }

    func isKept(segmentIndex index: Int) -> Bool {
        guard let id = shotID(forSegmentIndex: index) else { return false }
        return options.shotSettings(forID: id)?.kept == true
    }

    /// 0-based index into `selection` for a planned shot segment, or nil for cards or out-of-bounds indices.
    func selectionIndex(forSegmentIndex index: Int) -> Int? {
        guard let prepared,
              prepared.plan.segments.indices.contains(index),
              let item = prepared.plan.segments[index].item,
              prepared.healthyIndices.indices.contains(item),
              prepared.keys.indices.contains(item) else { return nil }
        let selIndex = prepared.healthyIndices[item]
        guard selection.indices.contains(selIndex),
              selection[selIndex].standardizedFileURL.path == prepared.keys[item].url.standardizedFileURL.path else {
            return nil
        }
        return selIndex
    }

    /// Stable shot ID for a planned shot segment, or nil for cards.
    func shotID(forSegmentIndex index: Int) -> String? {
        guard let selIndex = selectionIndex(forSegmentIndex: index) else { return nil }
        return options.shotID(at: selIndex, for: selection[selIndex])
    }

    /// Short plain-English reason for a planned segment, if Edit for Me recorded one.
    func reason(forSegmentIndex index: Int) -> String? {
        guard let plan, plan.segments.indices.contains(index) else { return nil }
        if let reason = plan.segments[index].reason, !reason.isEmpty { return reason }
        return shotID(forSegmentIndex: index).flatMap { options.shotSettings(forID: $0)?.reason }
    }

    /// Pin or unpin the shot at `segmentIndex`. Pinning locks its current file, clip range, duration and place among
    /// kept shots. Unpinning gives its length back to the pacing controls.
    func toggleKeep(segmentIndex index: Int) {
        guard let id = shotID(forSegmentIndex: index),
              let plan, plan.segments.indices.contains(index) else { return }
        let segment = plan.segments[index]
        var next = options
        var settings = next.shotSettings(forID: id) ?? UnifyShotSettings()
        if settings.kept {
            settings = UnifyShotSettings()
        } else {
            settings.kept = true
            if segment.kind == .clip {
                settings.sourceStart = segment.sourceStart
            }
            settings.duration = segment.duration
            if settings.reason == nil { settings.reason = segment.reason }
        }
        next.setShotSettings(settings, forID: id)
        options = next
    }

    /// Pin or unpin `url`. Kept for callers addressing a single-use file directly.
    func toggleKeep(_ url: URL) {
        if let prepared,
           let target = prepared.plan.segments.first(where: { seg in
               guard let item = seg.item, prepared.keys.indices.contains(item) else { return false }
               return prepared.keys[item].url.standardizedFileURL.path == url.standardizedFileURL.path
           }) {
            toggleKeep(segmentIndex: target.index)
            return
        }
        var next = options
        var settings = next.shotSettings(for: url) ?? UnifyShotSettings()
        if settings.kept {
            settings = UnifyShotSettings()
        } else {
            settings.kept = true
        }
        next.setShotSettings(settings, for: url)
        options = next
    }

    /// Drops files that were removed from the project from the remembered Edit for Me pool.
    func dropFromEditForMePool(_ urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        let removedPaths = Set(urls.map { $0.standardizedFileURL.path })
        editForMePool?.removeAll { removedPaths.contains($0.standardizedFileURL.path) }
        editForMeCandidates.removeAll { removedPaths.contains($0.item.url.standardizedFileURL.path) }
        swapCycle = nil
    }

    func dismissEditForMeNotice() {
        editForMeNotice = nil
    }

    func cancelEditForMe() {
        guard isEditingForMe else { return }
        stopEditForMe()
    }

    /// The reel is no longer the one Edit for Me read, so its result would undo the change.
    private func reelChanged() {
        guard !settlingShape else { return }
        if isEditingForMe {
            stopEditForMe(saying: Self.editForMeStopped)
        } else {
            // A slider drag is many changes. The first stops the run, and the rest leave the reason up.
            stopEditForMe(saying: editForMeNotice == Self.editForMeStopped ? editForMeNotice : nil)
        }
    }

    private func stopEditForMe(saying notice: String? = nil) {
        reelGeneration &+= 1
        editForMeTask?.cancel()
        editForMeTask = nil
        swapTask?.cancel()
        swapTask = nil
        swapCycle = nil
        if isSwappingShot { isSwappingShot = false }
        if isEditingForMe { isEditingForMe = false }
        if editForMeProgress != nil { editForMeProgress = nil }
        if editForMeNotice != notice { editForMeNotice = notice }
    }

    /// Build a first cut from the files in the reel (or `fallbackPool` when the reel is empty), leaving kept shots as
    /// they are. It is one step to undo. Any change to the reel meanwhile stops it, and the reel's own status and
    /// issues are never touched.
    func editForMe(candidates fallbackPool: [URL]) {
        stopEditForMe()
        // The reel's own files come first, in its order.
        let used = Set(selection.map(\.standardizedFileURL.path))
        let rest = (editForMePool ?? []).filter { !used.contains($0.standardizedFileURL.path) }
        let files = selection.isEmpty ? fallbackPool : selection + rest
        guard !files.isEmpty else {
            onFailure?(FailureText(
                doing: Self.editForMeAction,
                unaffected: "Your reel is unchanged.",
                reason: "Add at least one photo or video first."
            ))
            return
        }
        let generation = reelGeneration
        let reelCount = selection.count
        isEditingForMe = true
        editForMeProgress = nil
        editForMeTask = Task { [weak self] in
            do {
                guard let outcome = try await self?.firstCut(of: files, reelCount: reelCount, generation: generation) else { return }
                try Task.checkCancellation()
                guard let self, self.reelGeneration == generation else { return }
                self.editForMeTask = nil
                self.isEditingForMe = false
                self.editForMeProgress = nil
                self.useFirstCut(outcome.result, candidates: outcome.candidates, from: files)
                self.onSuccess?(Self.editForMeAction)
            } catch {
                guard let self, self.reelGeneration == generation else { return }
                self.editForMeTask = nil
                self.isEditingForMe = false
                self.editForMeProgress = nil
                if error is CancellationError { return }
                self.onFailure?(FailureText(
                    doing: Self.editForMeAction,
                    unaffected: "Your reel is unchanged.",
                    reason: FailureText.plainReason(for: error)
                ))
            }
        }
    }

    /// Shared candidate-gathering pipeline for Edit for Me and Swap Shot: gathers evidence and grades, filters
    /// unusable pool entries while keeping shot IDs aligned, measures files off the main actor, and resolves signals.
    private func gatherEditForMeCandidates(
        from files: [URL],
        reelCount: Int,
        options rawOptions: UnifyOptions,
        findMissingMoments: Bool,
        progress: (@Sendable (UnifyEditProgress) async -> Void)? = nil
    ) async throws -> (candidates: [UnifyEditCandidate], measured: Measured) {
        var options = rawOptions
        options.draft = false
        let evidence = await editForMeEvidence?(files) ?? [:]
        try Task.checkCancellation()
        let resolved = grades?(files) ?? files.map { _ in (Grade(), Data()) }
        let sources = zip(files, resolved).map { url, entry in
            UnifySource(url: url, grade: entry.grade, moments: clipMoments?(url) ?? ClipMoments())
        }
        let pool = try await Unify.editForMePool(sources, reelCount: reelCount, options: options, evidence: evidence)
        // The disk may be slow, so files are never checked on the main actor.
        let urls = pool.sources.map(\.url)
        let soundtrack = options.audio.soundtrack
        let stamps = await Task.detached(priority: .userInitiated) {
            (files: urls.map { UnifyWorkspace.fileStamp($0) }, soundtrack: soundtrack.map { UnifyWorkspace.fileStamp($0) })
        }.value
        try Task.checkCancellation()
        let fingerprints = Dictionary(zip(files, resolved).map { ($0, $1.fingerprint) }) { first, _ in first }
        let keys = zip(urls, stamps.files).map { url, stamp in
            Source(url: url, fingerprint: (fingerprints[url] ?? Data()) + stamp + Self.momentsStamp(clipMoments?(url)))
        }
        var measureOptions = options
        measureOptions.shotIDs = nil
        let clocks = currentCameraClocks
        let snapshot = Snapshot(sources: pool.sources, keys: keys, options: measureOptions,
                                soundtrackStamp: stamps.soundtrack, cameraClocks: clocks)
        let measured = try await measure(snapshot, reporting: false)
        guard currentCameraClocks == clocks else { throw CancellationError() }
        let candidates = try await Unify.editForMeCandidates(
            pool,
            items: measured.items,
            options: options,
            findMissingMoments: findMissingMoments,
            progress: progress
        )
        guard currentCameraClocks == clocks else { throw CancellationError() }
        if findMissingMoments {
            knownMomentsCheckedKeys.removeAll()
        }
        try Task.checkCancellation()
        return (candidates: candidates, measured: measured)
    }

    private func firstCut(
        of files: [URL],
        reelCount: Int,
        generation: Int
    ) async throws -> (result: UnifyEditForMeResult, candidates: [UnifyEditCandidate]) {
        let gathered = try await gatherEditForMeCandidates(
            from: files,
            reelCount: reelCount,
            options: options,
            findMissingMoments: true
        ) { [weak self] update in
            await MainActor.run {
                guard let self, self.isEditingForMe, self.reelGeneration == generation else { return }
                self.editForMeProgress = update
            }
        }
        let result = try Unify.editForMe(gathered.candidates, options: gathered.measured.options,
                                         soundtrack: gathered.measured.soundtrack)
        return (result: result, candidates: gathered.candidates)
    }

    private func useFirstCut(_ result: UnifyEditForMeResult, candidates: [UnifyEditCandidate], from files: [URL]) {
        var edited = result.commit.options
        // A new reel takes the shape of its pictures, as it does when files are added.
        edited.canvas = options.canvas
        if history.canvasFollowsMedia, let canvas = UnifyPlan.canvasFollowing(result.items) { edited.canvas = canvas }
        knownMomentsCheckedKeys.removeAll()
        replay(UnifyCommit(files: result.commit.files, options: edited), label: "Edit for Me")
        editForMePool = files
        editForMeCandidates = candidates
        editForMeNotice = result.notice
    }

    // MARK: Swap Shot

    /// 0-based shot index among photo/clip segments (excluding title/end cards) for a planned segment index.
    private func shotOrdinal(forSegmentIndex segmentIndex: Int) -> Int? {
        guard let plan, plan.segments.indices.contains(segmentIndex) else { return nil }
        let segment = plan.segments[segmentIndex]
        guard segment.kind == .photo || segment.kind == .clip else { return nil }
        var ordinal = 0
        for candidate in plan.segments {
            if candidate.index == segmentIndex { return ordinal }
            if candidate.kind == .photo || candidate.kind == .clip { ordinal += 1 }
        }
        return nil
    }

    /// The reel's own slots first (preserving repeats so `reelCount == selection.count`), followed by deduplicated
    /// unused files from the remembered Edit for Me pool and fallback pool.
    private func effectiveSwapPool(fallback fallbackPool: [URL]) -> [URL] {
        var seen = Set(selection.map(\.standardizedFileURL.path))
        var extras: [URL] = []
        for url in (editForMePool ?? []) + fallbackPool {
            let path = url.standardizedFileURL.path
            if seen.insert(path).inserted { extras.append(url) }
        }
        return selection + extras
    }

    /// Options with `shotIDs` sliced by `prepared.healthyIndices` so healthy slots keep their own IDs when an
    /// unreadable file sits elsewhere in `selection`.
    private func healthyOptions(for prepared: Prepared) -> UnifyOptions {
        var healthy = options
        let allIDs = options.resolvedShotIDs(for: selection)
        guard prepared.healthyIndices.allSatisfy({ allIDs.indices.contains($0) }) else { return healthy }
        let ids = prepared.healthyIndices.map { allIDs[$0] }
        let healthyPaths = prepared.sources.map(\.url.standardizedFileURL.path)
        let hasRepeats = Set(healthyPaths).count < healthyPaths.count
        healthy.shotIDs = (hasRepeats || ids != healthyPaths) ? ids : nil
        return healthy
    }

    /// Reinserts any unreadable `selection` slots into a commit built from healthy sources so Swap Shot and Duplicate
    /// Shot never silently drop unreadable files or scramble shot IDs.
    private func reinsertUnreadableSlots(into healthyCommit: UnifyCommit, prepared: Prepared) -> UnifyCommit {
        let healthySet = Set(prepared.healthyIndices)
        guard healthySet.count < selection.count else { return healthyCommit }
        let allIDs = options.resolvedShotIDs(for: selection)
        var nextFiles = healthyCommit.files
        var nextIDs = healthyCommit.shotIDs
        var nextOptions = healthyCommit.options
        var usedIDs = Set(nextIDs)
        for index in selection.indices where !healthySet.contains(index) {
            let url = selection[index]
            let origID = allIDs[index]
            let id = usedIDs.insert(origID).inserted ? origID : UnifyOptions.nextShotID(existing: usedIDs)
            usedIDs.insert(id)
            let insertAt = min(index, nextFiles.count)
            nextFiles.insert(url, at: insertAt)
            nextIDs.insert(id, at: insertAt)
            if let saved = options.shotSettings(forID: origID) {
                nextOptions.setShotSettings(saved, forID: id)
            }
        }
        nextOptions.shotIDs = nextIDs
        return UnifyCommit(files: nextFiles, options: nextOptions)
    }

    /// Plain-English reason why Swap Shot cannot run on `segmentIndex`, or nil when another Moment or unused file
    /// can be offered. Synchronous and zero-I/O so SwiftUI controls and context menus can call it directly.
    func swapShotUnavailableReason(forSegmentIndex segmentIndex: Int, fallbackPool: [URL]) -> String? {
        if isEditingForMe { return "Wait for Edit for Me to finish." }
        if isSwappingShot { return "Swapping this shot…" }
        if isUpdating { return "Wait for the reel to finish updating." }
        guard let prepared, prepared.plan.segments.indices.contains(segmentIndex) else {
            return "Select a shot on the timeline first."
        }
        let segment = prepared.plan.segments[segmentIndex]
        guard segment.kind == .photo || segment.kind == .clip,
              let shotIndex = shotOrdinal(forSegmentIndex: segmentIndex),
              let itemIndex = segment.item,
              prepared.items.indices.contains(itemIndex) else {
            return "Select a shot on the timeline first."
        }
        if let cycle = swapCycle, cycle.slotIndex == shotIndex, cycle.committedState == commit, cycle.choices.count > 1 {
            return nil
        }

        let item = prepared.items[itemIndex]
        let currentPath = item.url.standardizedFileURL.path
        let currentRange: ClosedRange<Double>? = if segment.kind == .clip, let start = segment.sourceStart {
            start...(start + max(0, segment.sourceDuration ?? segment.duration))
        } else {
            nil
        }

        // Check cached Edit for Me candidates first when available.
        if !editForMeCandidates.isEmpty {
            let byPath = Dictionary(editForMeCandidates.map { ($0.item.url.standardizedFileURL.path, $0) }) { first, _ in first }
            let shotSegments = prepared.plan.segments.filter { $0.kind == .photo || $0.kind == .clip }
            let reelCandidates: [UnifyEditCandidate] = shotSegments.compactMap { seg in
                guard let idx = seg.item, prepared.items.indices.contains(idx) else { return nil }
                let it = prepared.items[idx]
                return byPath[it.url.standardizedFileURL.path] ?? UnifyEditCandidate(item: it)
            }
            if reelCandidates.count == shotSegments.count,
               !Unify.swapAlternatives(forShotAt: shotIndex, in: reelCandidates, pool: editForMeCandidates,
                                       options: healthyOptions(for: prepared), plan: prepared.plan).isEmpty {
                return nil
            }
        }

        // Check another known Moment inside the trimmed range on the same clip not overlapping any shot of this clip.
        if item.kind == .clip, currentRange != nil {
            let usedRanges: [ClosedRange<Double>] = prepared.plan.segments.compactMap { seg in
                guard seg.kind == .clip, seg.source == currentPath, let start = seg.sourceStart else { return nil }
                let dur = seg.sourceDuration ?? seg.duration
                return dur > 0 ? start...(start + dur) : nil
            }
            if Unify.hasUnusedKnownMoment(in: item, trim: options.trim, avoiding: usedRanges) {
                return nil
            }
        }

        // Check whether there is any other file in the pool not already in the reel.
        let inReel = Set(selection.map(\.standardizedFileURL.path))
        let hasOtherFile = effectiveSwapPool(fallback: fallbackPool).contains { url in
            let path = url.standardizedFileURL.path
            return path != currentPath && !inReel.contains(path)
        }
        if hasOtherFile { return nil }
        return item.kind == .clip
            ? "No other Moments on this clip or other files to swap in."
            : "No other files to swap in."
    }

    /// Replaces the shot at `segmentIndex` with the next best choice (another Moment on the same clip or another
    /// usable file from the pool) in one undo step, without moving or changing any other shot. Pressing it again
    /// advances through the choices and comes round to the first.
    func swapShot(atSegmentIndex segmentIndex: Int, fallbackPool: [URL]) {
        guard swapShotUnavailableReason(forSegmentIndex: segmentIndex, fallbackPool: fallbackPool) == nil,
              let prepared,
              let shotIndex = shotOrdinal(forSegmentIndex: segmentIndex) else { return }

        // Continue an active swap cycle immediately without re-measuring.
        if let cycle = swapCycle, cycle.slotIndex == shotIndex, cycle.committedState == commit, cycle.choices.count > 1 {
            let nextIndex = (cycle.currentIndex + 1) % cycle.choices.count
            let nextChoice = cycle.choices[nextIndex]
            let swapped = Unify.applySwap(at: shotIndex, to: nextChoice, in: prepared.sources.map(\.url),
                                          options: healthyOptions(for: prepared), plan: prepared.plan)
            let nextCommit = reinsertUnreadableSlots(into: swapped, prepared: prepared)
            commitSwap(nextCommit, segmentIndex: segmentIndex,
                       nextCycle: SwapCycle(slotIndex: shotIndex, choices: cycle.choices,
                                            currentIndex: nextIndex, committedState: nextCommit))
            return
        }

        let segment = prepared.plan.segments[segmentIndex]
        guard let itemIndex = segment.item, prepared.items.indices.contains(itemIndex) else { return }
        let currentItem = prepared.items[itemIndex]
        let currentChoice = UnifyShotAlternative(
            file: currentItem.url.standardizedFileURL.path,
            start: segment.kind == .clip ? segment.sourceStart : nil,
            duration: segment.duration,
            reason: segment.reason ?? shotID(forSegmentIndex: segmentIndex).flatMap { options.shotSettings(forID: $0)?.reason }
        )
        let poolURLs = effectiveSwapPool(fallback: fallbackPool)

        // Fast path: every pool file is already in `editForMeCandidates`.
        let byPath = Dictionary(editForMeCandidates.map { ($0.item.url.standardizedFileURL.path, $0) }) { first, _ in first }
        let poolCovered = !editForMeCandidates.isEmpty
            && poolURLs.allSatisfy { byPath[$0.standardizedFileURL.path] != nil }
        if poolCovered {
            let shotSegments = prepared.plan.segments.filter { $0.kind == .photo || $0.kind == .clip }
            let reelCandidates: [UnifyEditCandidate] = shotSegments.compactMap { seg in
                guard let idx = seg.item, prepared.items.indices.contains(idx) else { return nil }
                let it = prepared.items[idx]
                return byPath[it.url.standardizedFileURL.path] ?? UnifyEditCandidate(item: it)
            }
            if reelCandidates.count == shotSegments.count {
                let alternatives = Unify.swapAlternatives(forShotAt: shotIndex, in: reelCandidates,
                                                          pool: editForMeCandidates,
                                                          options: healthyOptions(for: prepared), plan: prepared.plan)
                applyInitialSwap(alternatives: alternatives, currentChoice: currentChoice, shotIndex: shotIndex,
                                 segmentIndex: segmentIndex, prepared: prepared)
                return
            }
        }

        // Slow path: measure uncached pool files off the main actor without disturbing reel status or issues.
        let generation = reelGeneration
        let reelCount = selection.count
        let startOptions = options
        isSwappingShot = true
        swapTask?.cancel()
        swapTask = Task { [weak self] in
            do {
                guard let self else { return }
                let gathered = try await self.gatherEditForMeCandidates(
                    from: poolURLs,
                    reelCount: reelCount,
                    options: startOptions,
                    findMissingMoments: false
                )
                guard self.reelGeneration == generation, let livePrepared = self.prepared else { return }
                self.swapTask = nil
                self.isSwappingShot = false
                self.editForMeCandidates = gathered.candidates
                let candidateByPath = Dictionary(gathered.candidates.map { ($0.item.url.standardizedFileURL.path, $0) }) { first, _ in first }
                let shotSegments = livePrepared.plan.segments.filter { $0.kind == .photo || $0.kind == .clip }
                let reelCandidates: [UnifyEditCandidate] = shotSegments.compactMap { seg in
                    guard let idx = seg.item, livePrepared.items.indices.contains(idx) else { return nil }
                    let it = livePrepared.items[idx]
                    return candidateByPath[it.url.standardizedFileURL.path] ?? UnifyEditCandidate(item: it)
                }
                let alternatives = reelCandidates.count == shotSegments.count
                    ? Unify.swapAlternatives(forShotAt: shotIndex, in: reelCandidates, pool: gathered.candidates,
                                             options: self.healthyOptions(for: livePrepared), plan: livePrepared.plan)
                    : []
                self.applyInitialSwap(alternatives: alternatives, currentChoice: currentChoice, shotIndex: shotIndex,
                                      segmentIndex: segmentIndex, prepared: livePrepared)
            } catch {
                guard let self, self.reelGeneration == generation else { return }
                self.swapTask = nil
                self.isSwappingShot = false
                if error is CancellationError { return }
                self.onFailure?(FailureText(
                    doing: Self.swapShotAction,
                    unaffected: "Your reel is unchanged.",
                    reason: FailureText.plainReason(for: error)
                ))
            }
        }
    }

    private func applyInitialSwap(
        alternatives: [UnifyShotAlternative],
        currentChoice: UnifyShotAlternative,
        shotIndex: Int,
        segmentIndex: Int,
        prepared: Prepared
    ) {
        guard let first = alternatives.first else {
            onFailure?(FailureText(
                doing: Self.swapShotAction,
                unaffected: "Your reel is unchanged.",
                reason: "There are no other usable Moments or files to swap in."
            ))
            return
        }
        let choices = [currentChoice] + alternatives
        let swapped = Unify.applySwap(at: shotIndex, to: first, in: prepared.sources.map(\.url),
                                      options: healthyOptions(for: prepared), plan: prepared.plan)
        let nextCommit = reinsertUnreadableSlots(into: swapped, prepared: prepared)
        commitSwap(nextCommit, segmentIndex: segmentIndex,
                   nextCycle: SwapCycle(slotIndex: shotIndex, choices: choices, currentIndex: 1, committedState: nextCommit))
    }

    private func commitSwap(_ nextCommit: UnifyCommit, segmentIndex: Int, nextCycle: SwapCycle) {
        let keptPool = editForMePool
        let keptCandidates = editForMeCandidates
        pendingInspectedSegment = segmentIndex
        replay(nextCommit, label: "Swap Shot", preservingPool: true)
        editForMePool = keptPool
        editForMeCandidates = keptCandidates
        swapCycle = nextCycle
        onSuccess?(Self.swapShotAction)
    }

    /// Adds the same recording again immediately after `segmentIndex`, starting with its next best unused Moment
    /// (or the part after this one if there is no other), as one undo step.
    func duplicateShot(atSegmentIndex segmentIndex: Int) {
        guard !isUpdating,
              let prepared,
              let shotIndex = shotOrdinal(forSegmentIndex: segmentIndex) else { return }
        let duplicated = Unify.duplicateShot(
            at: shotIndex,
            in: prepared.sources.map(\.url),
            items: prepared.items,
            options: healthyOptions(for: prepared),
            plan: prepared.plan
        )
        let nextCommit = reinsertUnreadableSlots(into: duplicated, prepared: prepared)
        let keptPool = editForMePool
        let keptCandidates = editForMeCandidates
        pendingInspectedSegment = segmentIndex + 1
        replay(nextCommit, label: "Duplicate Shot", preservingPool: true)
        editForMePool = keptPool
        editForMeCandidates = keptCandidates
    }

    /// Source URL of the currently inspected storyboard shot, or nil for title/end cards or when no shot is selected.
    var inspectedShotURL: URL? {
        guard let index = inspectedSegment else { return nil }
        return sourceURL(forSegmentIndex: index)
    }

    /// Source URL for a planned segment index, or nil for title/end cards or out-of-bounds indices.
    func sourceURL(forSegmentIndex index: Int) -> URL? {
        guard let prepared,
              prepared.plan.segments.indices.contains(index),
              let item = prepared.plan.segments[index].item,
              prepared.keys.indices.contains(item)
        else { return nil }
        return prepared.keys[item].url
    }

    /// Effective clip-audio keep/mute state (accounting for template defaults).
    var keepsClipAudio: Bool {
        switch options.audio.clipAudio {
        case .style: options.style.recipe.keepsClipAudio
        case .keep: true
        case .mute: false
        }
    }

    /// Toggles file audio between Keep and Mute.
    func toggleClipAudioMute() {
        options.audio.clipAudio = keepsClipAudio ? .mute : .keep
        onAudioChanged?()
    }

    // MARK: NLE Timeline Edit Actions

    /// Reorders a shot segment in `selection` when `options.order == .given`.
    func reorderSegment(fromIndex: Int, toIndex: Int) {
        guard options.order == .given,
              fromIndex != toIndex,
              let fromSel = selectionIndex(forSegmentIndex: fromIndex),
              let toSel = selectionIndex(forSegmentIndex: toIndex) else { return }
        moveShot(atSelectionIndex: fromSel, toSelectionIndex: toSel)
    }

    /// Commits a resized transition duration from the NLE timeline bowtie/diamond drag.
    func resizeTransition(seconds: Double) {
        guard seconds.isFinite, options.recipe.transition != .cut else { return }
        let clamped = min(3.0, max(0.05, (seconds * 20).rounded() / 20))
        options.transitionSeconds = clamped
        onTransitionChanged?()
    }

    /// Updates a title or end card's duration from an NLE timeline edge trim.
    func trimCardDuration(segmentIndex: Int, newDuration: Double) {
        guard let plan, plan.segments.indices.contains(segmentIndex), newDuration.isFinite else { return }
        let segment = plan.segments[segmentIndex]
        let range = UnifyCard.secondsRange
        let clamped = min(range.upperBound, max(range.lowerBound, (newDuration * 10).rounded() / 10))
        switch segment.kind {
        case .title:
            options.title?.seconds = clamped
        case .end:
            options.endCard?.seconds = clamped
        case .photo, .clip:
            break
        }
    }

    /// Applies an NLE timeline trim edge delta to a title/end card or still photo segment.
    func trimSegmentEdge(segmentIndex: Int, isLeading: Bool, delta: Double) {
        guard let plan, plan.segments.indices.contains(segmentIndex), delta.isFinite, abs(delta) > 1e-4 else { return }
        let segment = plan.segments[segmentIndex]
        let proposed = segment.duration + (isLeading ? -delta : delta)
        switch segment.kind {
        case .title, .end:
            trimCardDuration(segmentIndex: segmentIndex, newDuration: proposed)
        case .photo:
            let clamped = min(20.0, max(0.5, (proposed * 10).rounded() / 10))
            // After Edit for Me each shot has its own length, so a trim changes this one and leaves the others.
            let isEdited = options.shots.values.contains { !$0.kept }
            if let id = shotID(forSegmentIndex: segmentIndex), isEdited || options.shotSettings(forID: id) != nil {
                var shot = options.shotSettings(forID: id) ?? UnifyShotSettings()
                shot.duration = clamped
                var next = options
                next.setShotSettings(shot, forID: id)
                options = next
            } else {
                options.photoSeconds = clamped
            }
        case .clip:
            break
        }
    }

    /// Removes the currently selected shot (or title/end card) from the reel. Undoable with ⌘Z.
    func removeSelectedSegment() {
        if let index = inspectedSegment, selectionIndex(forSegmentIndex: index) != nil {
            removeShot(atSegmentIndex: index)
            return
        }
        guard let plan, let index = inspectedSegment, plan.segments.indices.contains(index) else { return }
        switch plan.segments[index].kind {
        case .title:
            options.title = nil
        case .end:
            options.endCard = nil
        case .photo, .clip:
            break
        }
    }

    /// The current failure message, when planning or analysis failed.
    var statusError: String? {
        if case let .failed(message) = status { return message }
        return nil
    }

    /// What the reel is waiting for, for the row where Export is. Nil when nothing is being worked out.
    var updateProgress: (title: String, fraction: Double?, detail: String?)? {
        guard isUpdating else { return nil }
        guard case let .analyzing(done, total) = status, total > 0 else { return ("Updating the reel", nil, nil) }
        return ("Reading your files", Double(done) / Double(total), "\(min(done + 1, total)) of \(total)")
    }

    // MARK: Orientation mismatch helper (UX-045)

    struct OrientationMismatch: Equatable {
        let mismatchedCount: Int
        let totalCount: Int
        let clipsArePortrait: Bool
        let suggestedCanvas: UnifyOptions.Canvas
        let suggestedLabel: String

        var key: String {
            "\(suggestedCanvas.rawValue)-\(mismatchedCount)-\(totalCount)-\(clipsArePortrait)"
        }
    }

    /// Reports when a strict majority of clips in the reel clash with the active canvas orientation.
    var activeOrientationMismatch: OrientationMismatch? {
        guard let prepared, options.canvas != settledCanvas,
              let mismatch = UnifyPlan.orientationMismatch(items: prepared.items, canvas: options.canvas)
        else { return nil }
        let clipsArePortrait = mismatch.suggestedCanvas.isPortrait
        let candidate = OrientationMismatch(
            mismatchedCount: mismatch.mismatchedCount,
            totalCount: mismatch.totalCount,
            clipsArePortrait: clipsArePortrait,
            suggestedCanvas: mismatch.suggestedCanvas,
            suggestedLabel: clipsArePortrait ? "Instagram Reel 9:16" : "Landscape 16:9 · YouTube"
        )
        guard dismissedOrientationMismatchKey != candidate.key else { return nil }
        return candidate
    }

    func dismissOrientationMismatch() {
        if let mismatch = activeOrientationMismatch {
            dismissedOrientationMismatchKey = mismatch.key
        }
    }

    func acceptOrientationMismatch(_ canvas: UnifyOptions.Canvas) {
        dismissedOrientationMismatchKey = nil
        options.canvas = canvas
    }

    // MARK: Undo and recorded commits

    /// The reel as committed now: the selection in order and the options.
    var commit: UnifyCommit { UnifyCommit(files: selection, options: options) }
    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }
    /// "Undo Choose Night Vibe", for the Edit menu and shortcut tooltips.
    var undoTitle: String? { history.undoTitle.map(UnifyFormat.reelWording) }
    var redoTitle: String? { history.redoTitle.map(UnifyFormat.reelWording) }
    /// Labels of the steps that can be undone, most recent first.
    var undoLabels: [String] { history.undoLabels.map(UnifyFormat.reelWording) }

    /// Record the state before a change to the selection or options. Slider drags and typing in a card coalesce
    /// into one step while changes keep arriving within `UnifyHistory.coalescingWindow`.
    private func recordCommit(_ previous: UnifyCommit) {
        guard !applyingCommit else { return }
        let current = commit
        guard let label = history.record(from: previous, to: current, at: ProcessInfo.processInfo.systemUptime) else { return }
        onCommit?(previous, current, label, UnifyHistory.coalescedLabels.contains(label))
        onStateChanged?()
    }

    /// Undo the last change to the Unify selection, order or options. Grade edits are undone on their own tabs.
    func undo() {
        let stopsEditing = isEditingForMe
        guard let step = history.undo(from: commit) else { return }
        restore(step.state)
        if !stopsEditing { editForMeNotice = nil }
        offersCanvasChoice = startedEmpty && selection.isEmpty
        onStateChanged?()
    }

    func redo() {
        let stopsEditing = isEditingForMe
        guard let step = history.redo(from: commit) else { return }
        restore(step.state)
        if !stopsEditing { editForMeNotice = nil }
        onStateChanged?()
    }

    /// Replace the selection and options with `recorded`, such as a reel recipe read with `UnifyCommit.read(from:)`
    /// or the result of a workflow's Unify steps. It is one undoable step named `label`, and is recorded as one.
    func replay(_ recorded: UnifyCommit, label: String = "Open Reel Settings", preservingPool: Bool = false) {
        // A file can be in the Reel more than once, so repeats stay.
        var options = recorded.options
        // Settings follow each shot when a virtual copy becomes its original.
        options.shotIDs = recorded.shotIDs
        let recorded = UnifyCommit(files: recorded.files.map(\.mediaFile), options: options)
        let previous = commit
        guard history.record(from: previous, to: recorded, label: label) else { return }
        if !preservingPool, recorded.files != previous.files {
            editForMePool = nil
            editForMeCandidates = []
        }
        restore(recorded)
        onCommit?(previous, recorded, label, false)
        onStateChanged?()
    }

    /// Write the current reel as `files.json` and `options.json`, which
    /// `lutty-cli unify run OUT.mp4 --files-from files.json --options-file options.json` replays.
    func writeCommit(to folder: URL, replacing: Bool) throws {
        try commit.write(to: folder, replacing: replacing)
    }

    private func restore(_ state: UnifyCommit) {
        applyingCommit = true
        defer { applyingCommit = false }
        selection = state.files
        options = state.options
        let selected = Set(selection)
        issues = issues.filter { selected.contains($0.key) }
        scheduleRefresh(after: .zero)
    }

    /// Stashes the user's current reel selection, options, and undo history, then clears the reel for a guided tutorial (`UX-287`).
    /// Runs inside `applyingCommit = true` so zero undo or Automation entries are recorded.
    func stashReelForTutorial() {
        stopEditForMe()
        if stashedTutorialReel == nil {
            stashedTutorialReel = (selection: selection, options: options, history: history)
        }
        applyingCommit = true
        defer { applyingCommit = false }
        history = UnifyHistory()
        selection = []
        options = UnifyOptions()
        issues = [:]
        scheduleRefresh(after: .zero)
    }

    /// Restores the user's stashed reel selection, options, and undo history after a guided tutorial ends or is cancelled (`UX-287`).
    /// Runs inside `applyingCommit = true` so zero undo or Automation entries are recorded.
    func restoreStashedReelAfterTutorial() {
        guard let stashed = stashedTutorialReel else { return }
        stopEditForMe()
        editForMePool = nil
        editForMeCandidates = []
        pendingInspectedSegment = nil
        stashedTutorialReel = nil
        applyingCommit = true
        defer { applyingCommit = false }
        history = stashed.history
        selection = stashed.selection
        options = stashed.options
        let selected = Set(selection)
        issues = issues.filter { selected.contains($0.key) }
        scheduleRefresh(after: .zero)
    }

    // MARK: Planning

    /// Re-read grades and plan again. Call when the tab appears, since edits happen on other tabs.
    func refresh() {
        knownMomentsCheckedKeys.removeAll()
        scheduleRefresh(after: .zero)
    }

    private func scheduleRefresh(after delay: Duration = .milliseconds(160), force: Bool = false) {
        refreshTask?.cancel()
        pendingRefresh = !selection.isEmpty
        refreshTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            await self.rebuild(force: force)
        }
    }

    /// Stops measuring. Nothing is planned until something changes.
    func cancelRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        guard isUpdating else { return }
        pendingRefresh = false
        status = prepared == nil ? .empty : .ready
    }

    /// Read a failed file again, or every file with a problem when `url` is nil, and plan again.
    func retry(_ url: URL? = nil) {
        let targets = Set(url.map { [$0] } ?? Array(issues.keys))
        items = items.filter { !targets.contains($0.key.url) }
        speechMeasuredKeys = speechMeasuredKeys.filter { items[$0] != nil }
        knownMomentsCheckedKeys = knownMomentsCheckedKeys.filter { items[$0] != nil }
        itemUse = itemUse.filter { items[$0.key] != nil }
        for target in targets { issues[target] = nil }
        if url == nil, soundtrackIssue != nil { retrySoundtrack() }
        thumbnailCache.removeAll()
        stillError = nil
        scheduleRefresh(after: .zero, force: true)
    }

    /// Check and analyze the soundtrack again, for example after replacing the file.
    func retrySoundtrack() {
        if let url = options.audio.soundtrack { soundtracks[url] = nil }
        validatedSoundtrack = nil
        soundtrackIssue = nil
        scheduleRefresh(after: .zero, force: true)
    }

    /// A file could not be read during analysis or rendering.
    private struct ItemFailure: LocalizedError {
        let names: [String]
        var errorDescription: String? {
            let subject = names.count == 1 ? names[0] : "\(names.count) files"
            return "Could not use \(subject). Retry, or remove \(names.count == 1 ? "it" : "them") from the reel."
        }
    }

    /// The soundtrack could not be checked or analyzed.
    private struct SoundtrackFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func snapshot() -> Snapshot {
        let resolved = grades?(selection) ?? selection.map { _ in (Grade(), Data()) }
        var options = options
        options.draft = false
        let sources = zip(selection, resolved).map { url, entry in
            UnifySource(url: url, grade: entry.grade, moments: clipMoments?(url) ?? ClipMoments())
        }
        let keys = zip(selection, resolved).map { url, entry in
            Source(url: url, fingerprint: entry.fingerprint + Self.fileStamp(url) + Self.momentsStamp(clipMoments?(url)))
        }
        return Snapshot(sources: sources, keys: keys, options: options,
                        soundtrackStamp: options.audio.soundtrack.map(Self.fileStamp),
                        cameraClocks: currentCameraClocks)
    }

    private nonisolated static func momentsStamp(_ moments: ClipMoments?) -> Data {
        guard let moments, !moments.moments.isEmpty else { return Data() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(moments)) ?? Data()
    }

    /// The identity, size and modification time of the file at `url`, following symbolic links, or a fixed marker
    /// when it cannot be read. A file replaced or rewritten at the same path gets a new stamp.
    nonisolated static func fileStamp(_ url: URL) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(UnifyFileFingerprint.resolved(url))) ?? Data()
    }

    /// Plan again when the saved grades may have changed while the Unify tab is on screen, for example after undo or
    /// redo of an editor edit. Unchanged grades leave the storyboard as it is.
    func gradesChanged() { scheduleRefresh() }

    private var currentCameraClocks: CameraClocks { cameraClocks?() ?? CameraClocks() }

    /// Re-plan with updated camera clock corrections so Date order reflects the new offsets.
    func cameraClocksChanged() {
        cachedCameraClocks = currentCameraClocks
        items.removeAll()
        speechMeasuredKeys.removeAll()
        knownMomentsCheckedKeys.removeAll()
        itemUse.removeAll()
        editForMeCandidates = []
        if isEditingForMe {
            stopEditForMe(saying: "Edit for Me stopped because camera clocks changed.")
        } else {
            stopEditForMe(saying: editForMeNotice)
        }
        scheduleRefresh()
    }

    private func rebuild(force: Bool = false) async {
        let snapshot = snapshot()
        let selected = Set(selection)
        if issues.keys.contains(where: { !selected.contains($0) }) { issues = issues.filter { selected.contains($0.key) } }
        guard !snapshot.sources.isEmpty else {
            pendingRefresh = false
            forgetPlayback()
            publish(nil)
            still = nil
            stillError = nil
            isStale = false
            soundtrackIssue = nil
            status = .empty
            return
        }
        if !force, let prepared, prepared.signature == snapshot.signature {
            pendingRefresh = false
            isStale = false
            if status != .ready { status = .ready }
            playIfWaiting()
            scheduleIdlePreview()
            return
        }
        // A different order, selection or grade makes the storyboard stale; options only re-plan. The last frame
        // stays on screen, marked out of date, until the new storyboard has one.
        if prepared != nil, prepared?.snapshotKeys != snapshot.keys { publish(nil) }
        do {
            let next = try await prepare(snapshot, reporting: true)
            guard !Task.isCancelled else { return }
            pendingRefresh = false
            soundtrackIssue = nil
            isStale = false
            publish(next)
            status = .ready
            pruneCaches(keeping: next)
            followMediaShape(next)
            playIfWaiting()
            scheduleIdlePreview()
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            pendingRefresh = false
            soundtrackIssue = (error as? SoundtrackFailure)?.message
            // Keep the last good storyboard visible but out of date. It no longer matches what would be exported, so
            // playback stops, and playing or exporting waits for a plan that succeeds.
            playsWhenPlanned = false
            stopLive()
            if prepared != nil || draftPlaysOut {
                isStale = prepared != nil
                discardDraft()
            }
            status = .failed(FailureText.plainReason(for: error))
        }
    }

    /// A new project's first media sets its shape, once. The shape belongs to the step that added the media: it is
    /// recorded after it and undone with it. The storyboard plans again with it.
    private func followMediaShape(_ prepared: Prepared) {
        guard history.canvasFollowsMedia else { return }
        let before = commit
        let canvas = UnifyPlan.canvasFollowing(prepared.items) ?? options.canvas
        history.settleCanvas(canvas)
        guard canvas != options.canvas else { return }
        applyingCommit = true
        settlingShape = true
        options.canvas = canvas
        settlingShape = false
        applyingCommit = false
        onCommit?(before, commit, "Set Reel Shape", false)
        onStateChanged?()
    }

    /// Measure the sources, then plan off the main actor.
    private func prepare(_ snapshot: Snapshot, reporting: Bool) async throws -> Prepared {
        let measured = try await measure(snapshot, reporting: reporting)
        let (options, plan) = try await Self.makePlan(measured.items, options: measured.options, staysShort: !isProjectReel,
                                                      soundtrack: measured.soundtrack, itemIssues: measured.itemIssues)
        return Prepared(sources: measured.sources, keys: measured.keys, healthyIndices: measured.healthyIndices,
                        snapshotKeys: snapshot.keys, options: options, signature: snapshot.signature,
                        items: measured.items, soundtrack: measured.soundtrack, plan: plan,
                        failedIssues: measured.failed)
    }

    private struct Measured {
        let sources: [UnifySource]
        let keys: [Source]
        let healthyIndices: [Int]
        let items: [UnifyItem]
        let options: UnifyOptions
        let soundtrack: UnifySoundtrack?
        /// Why files could not be read, by file and as the plan lists them.
        let failed: [URL: String]
        let itemIssues: [UnifyPlan.ItemIssue]
    }

    /// Analyze the sources not yet measured with their current grade and file.
    /// Analysis is cached per file revision and grade; the analyses this plan uses are held locally, so pruning by a
    /// plan that finishes first cannot remove them. When some files fail analysis and at least one healthy source
    /// remains, the failures are isolated into `issues` and `plan.itemIssues` so healthy shots stay playable and
    /// exportable (`UX-292`). Without `reporting` the reel's own status and issues stay as they are.
    private func measure(_ snapshot: Snapshot, reporting: Bool) async throws -> Measured {
        try snapshot.options.validate()
        let measuresSpeech = snapshot.options.audio.soundtrack != nil && snapshot.options.audio.duck
        let cameraClocks = snapshot.cameraClocks
        if cachedCameraClocks != currentCameraClocks {
            cachedCameraClocks = currentCameraClocks
            items.removeAll()
            speechMeasuredKeys.removeAll()
            knownMomentsCheckedKeys.removeAll()
            itemUse.removeAll()
            editForMeCandidates = []
        }
        var analyzed: [Source: UnifyItem] = [:]
        if currentCameraClocks == cameraClocks {
            for key in snapshot.keys {
                if let item = items[key] {
                    let needsSpeech = measuresSpeech && item.hasAudio && item.speechRanges == nil
                        && !speechMeasuredKeys.contains(key)
                    let needsKnownMoments = item.kind == .clip && item.knownMoments.isEmpty
                        && !knownMomentsCheckedKeys.contains(key)
                    if !needsSpeech && !needsKnownMoments {
                        analyzed[key] = item
                    }
                }
            }
        }
        // Deduplicate by `Source` key so repeated shots of the same file are only analysed once.
        var queuedKeys: Set<Source> = []
        let missing = snapshot.keys.indices.filter { index in
            let key = snapshot.keys[index]
            return analyzed[key] == nil && queuedKeys.insert(key).inserted
        }
        // Every file is tried, so one unreadable file is reported alongside any others rather than hiding them.
        var failed: [URL: String] = [:]
        if reporting, !missing.isEmpty { status = .analyzing(done: 0, total: missing.count) }
        let engine = engine
        let sources = snapshot.sources
        let keys = snapshot.keys
        let upcoming = OSAllocatedUnfairLock(initialState: missing[...])
        var done = 0
        try await withOrderedAnalysis(limit: Unify.analysisWidth(for: missing.map { sources[$0] }), read: {
            upcoming.withLock { $0.popFirst() }
        }, analyse: { index -> (Int, Result<UnifyItem?, any Error>) in
            // Another plan may have measured it since.
            if await self.currentCameraClocks == cameraClocks, var cached = await self.items[keys[index]] {
                let alreadyTried = await self.speechMeasuredKeys.contains(keys[index])
                let alreadyCheckedMoments = await self.knownMomentsCheckedKeys.contains(keys[index])
                let needsSpeech = measuresSpeech && cached.hasAudio && cached.speechRanges == nil && !alreadyTried
                let needsKnownMoments = cached.kind == .clip && cached.knownMoments.isEmpty && !alreadyCheckedMoments
                if !needsSpeech && !needsKnownMoments {
                    return (index, .success(cached))
                }
                do {
                    if needsSpeech {
                        cached.speechRanges = try await Unify.measuredSpeechRanges(for: sources[index])
                    }
                    if needsKnownMoments, let duration = cached.duration {
                        cached.knownMoments = await Unify.knownMoments(for: sources[index], duration: duration)
                    }
                    return (index, .success(cached))
                } catch {
                    return (index, .failure(error))
                }
            }
            do {
                return (index, .success(try await Unify.analyze([sources[index]], engine: engine,
                                                                measuresSpeech: measuresSpeech,
                                                                cameraClocks: cameraClocks).first))
            } catch {
                return (index, .failure(error))
            }
        }, consume: { index, result in
            try Task.checkCancellation()
            let key = keys[index]
            do {
                guard let item = try result.get() else {
                    throw LuttyError.message("\(key.url.itemName) could not be read.")
                }
                if currentCameraClocks == cameraClocks {
                    items[key] = item
                    if measuresSpeech && item.hasAudio {
                        speechMeasuredKeys.insert(key)
                    }
                    if item.kind == .clip {
                        knownMomentsCheckedKeys.insert(key)
                    }
                }
                analyzed[key] = item
                if reporting { issues[key.url] = nil }
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                failed[key.url] = Self.describe(error, for: key.url)
            }
            done += 1
            if reporting, done < missing.count { status = .analyzing(done: done, total: missing.count) }
            return true
        })
        try Task.checkCancellation()
        var healthySources: [UnifySource] = []
        var healthyKeys: [Source] = []
        var healthyItems: [UnifyItem] = []
        var healthyIndices: [Int] = []
        var itemIssues: [UnifyPlan.ItemIssue] = []
        var seenFailedPaths: Set<String> = []
        for (index, key) in snapshot.keys.enumerated() {
            if let item = analyzed[key] {
                healthySources.append(snapshot.sources[index])
                healthyKeys.append(key)
                healthyItems.append(item)
                healthyIndices.append(index)
            } else if let reason = failed[key.url], seenFailedPaths.insert(key.url.standardizedFileURL.path).inserted {
                itemIssues.append(UnifyPlan.ItemIssue(file: key.url.path, readError: reason))
            }
        }
        if healthyItems.isEmpty {
            if reporting, !failed.isEmpty { issues.merge(failed) { $1 } }
            var seenNames: Set<String> = []
            let names = snapshot.keys.map(\.url).compactMap { url -> String? in
                guard failed[url] != nil, seenNames.insert(url.standardizedFileURL.path).inserted else { return nil }
                return url.itemName
            }
            throw ItemFailure(names: names)
        }
        var healthyOptions = snapshot.options
        if let existingIDs = snapshot.options.shotIDs, existingIDs.count == snapshot.keys.count {
            healthyOptions.shotIDs = healthyIndices.map { existingIDs[$0] }
        }
        if reporting, !failed.isEmpty {
            issues.merge(failed) { $1 }
        }
        if currentCameraClocks == cameraClocks {
            touch(healthyKeys)
        }
        if reporting { status = .planning }
        var soundtrack: UnifySoundtrack?
        if let url = snapshot.options.audio.soundtrack, let stamp = snapshot.soundtrackStamp {
            do {
                // Match the CLI: a soundtrack the render cannot mix fails planning, with or without Beat Sync.
                // An unchanged file that passed is not checked again.
                if validatedSoundtrack?.url != url || validatedSoundtrack?.stamp != stamp {
                    try await Unify.validateSoundtrack(url)
                    validatedSoundtrack = (url, stamp)
                }
                if snapshot.options.recipe.beatSync {
                    if let cached = soundtracks[url], cached.stamp == stamp {
                        soundtrack = cached.soundtrack
                    } else {
                        let result = try await Unify.analyzeSoundtrack(url)
                        soundtracks[url] = AnalyzedSoundtrack(stamp: stamp, soundtrack: result)
                        soundtrack = result
                    }
                }
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                throw SoundtrackFailure(message: FailureText.plainReason(for: error))
            }
        }
        try Task.checkCancellation()
        return Measured(sources: healthySources, keys: healthyKeys, healthyIndices: healthyIndices,
                        items: healthyItems, options: healthyOptions, soundtrack: soundtrack,
                        failed: failed, itemIssues: itemIssues)
    }

    /// Plan on a background thread: a long clip's loudest-window search must not stall the interface.
    private nonisolated static func makePlan(_ items: [UnifyItem], options: UnifyOptions, staysShort: Bool = false,
                                             soundtrack: UnifySoundtrack?,
                                             itemIssues: [UnifyPlan.ItemIssue] = []) async throws -> (UnifyOptions, UnifyPlan) {
        let work = Task.detached(priority: .userInitiated) {
            let options = staysShort ? try options.keptShort(for: items) : options
            return (options, try Unify.plan(items: items, options: options, soundtrack: soundtrack, itemIssues: itemIssues))
        }
        return try await withTaskCancellationHandler {
            let plan = try await work.value
            try Task.checkCancellation()
            return plan
        } onCancel: {
            work.cancel()
        }
    }

    private func touch(_ keys: [Source]) {
        for key in keys {
            useClock += 1
            itemUse[key] = useClock
        }
    }

    /// Drop analyses no plan is likely to need again: keep the revisions in `prepared`, up to `retainedRevisions`
    /// recent earlier revisions of each file so undoing a grade edit is instant, and at most `retainedUnselected`
    /// analyses of files no longer selected. Thumbnails of dropped revisions go too, and soundtrack analyses are kept
    /// for the current track and a few recent ones.
    private func pruneCaches(keeping prepared: Prepared) {
        let live = Set(prepared.keys)
        let selected = Set(prepared.keys.map(\.url))
        var drop: [Source] = []
        var unselected: [Source] = []
        for (url, keys) in Dictionary(grouping: items.keys.filter { !live.contains($0) }, by: \.url) {
            let recent = keys.sorted { (itemUse[$0] ?? 0) > (itemUse[$1] ?? 0) }
            drop += recent.dropFirst(Self.retainedRevisions)
            if !selected.contains(url) { unselected += recent.prefix(Self.retainedRevisions) }
        }
        drop += unselected.sorted { (itemUse[$0] ?? 0) > (itemUse[$1] ?? 0) }.dropFirst(Self.retainedUnselected)
        for key in drop {
            items[key] = nil
            speechMeasuredKeys.remove(key)
            knownMomentsCheckedKeys.remove(key)
            itemUse[key] = nil
        }
        if !drop.isEmpty {
            // Thumbnail keys end with the fingerprints of the revisions they show.
            let gone = drop.map(\.fingerprint).filter { !$0.isEmpty }
            thumbnailCache = thumbnailCache.filter { key, _ in !gone.contains { key.range(of: $0) != nil } }
        }
        let current = prepared.options.audio.soundtrack
        if soundtracks.count > Self.retainedSoundtracks {
            for url in soundtracks.keys where url != current { soundtracks[url] = nil }
        }
    }

    private func publish(_ next: Prepared?) {
        clearHoverPreview()
        // What is on screen now, and the storyboard that time belongs to.
        let shown: (plan: UnifyPlan, time: Double)?
        if livePlays, let live = liveIfLoaded, let reel = live.reel {
            shown = (reel.plan, live.time)
        } else if showsDraft, playing, playbackRate > 0, let draftPlan {
            shown = (draftPlan, inspectTime)
        } else {
            shown = nil
        }
        let keepsPlace = playbackPosition.inPlace
        let earlier = lastPlan
        prepared = next
        preparedLiveReel = nil
        if let next { lastPlan = next.plan }
        playbackPosition.navigate(inPlace: keepsPlace)
        thumbnails = [:]
        thumbnailTask?.cancel()
        if let draftSignature {
            if draftSignature == next?.signature {
                draftPlaysOut = false
            } else if showsDraft, playing, draft == .ready, playbackRate > 0 {
                draftPlaysOut = true
            } else {
                discardDraft()
            }
        }
        if case .failed = draft { draft = .none }
        guard let next else {
            inspectedSegment = nil
            stillTask?.cancel()
            stillPending = false
            return
        }
        // Frame problems are found again by rendering the new storyboard; isolated analysis issues stay visible.
        issues = next.failedIssues
        stillError = nil
        if let shown, livePlays || !draftIsCurrent, let reel = try? liveReel(for: next) {
            // Playback carries on, and shows the change as soon as its first pictures are ready.
            let start = next.plan.time(following: shown.time + 0.3 * playbackRate, in: shown.plan)
            startLive(reel, from: start)
            inspectTime = start
            inspectedSegment = next.plan.activeSegments(at: start).last?.index
            renderThumbnails(next)
            return
        }
        if let pending = pendingInspectedSegment {
            pendingInspectedSegment = nil
            if next.plan.segments.indices.contains(pending) {
                inspectedSegment = pending
                inspectTime = next.plan.posterTime(for: pending)
                renderStill()
                renderThumbnails(next)
                return
            }
        }
        if keepsPlace, let earlier {
            inspectTime = next.plan.time(following: inspectTime, in: earlier)
            inspectedSegment = next.plan.activeSegments(at: inspectTime).last?.index
            renderStill()
            renderThumbnails(next)
            return
        }
        if let inspectedSegment, !next.plan.segments.indices.contains(inspectedSegment) { self.inspectedSegment = nil }
        // A new storyboard opens on its first photo or clip rather than a title card or fade-in, which are often black.
        if inspectedSegment == nil, let first = next.plan.segments.first(where: { $0.item != nil }) {
            inspectedSegment = first.index
        }
        inspectTime = min(inspectTime, max(0, next.plan.duration - 1 / Double(next.plan.fps)))
        if let inspectedSegment { inspectTime = next.plan.posterTime(for: inspectedSegment) }
        renderStill()
        renderThumbnails(next)
    }

    /// A plain reason for a file that cannot be read, naming a file that is no longer where it was.
    private nonisolated static func describe(_ error: Error, for url: URL) -> String {
        if !FileManager.default.isReadableFile(atPath: url.path) {
            return "\(url.itemName) can no longer be found. It may have been moved, renamed or deleted."
        }
        return FailureText.plainReason(for: error)
    }

    /// Attribute a frame that could not be rendered to the files it uses: those that are missing, or all of them.
    private func noteFrameFailure(_ error: Error, items indices: [Int], in prepared: Prepared) {
        let urls = Array(Set(indices.filter(prepared.keys.indices.contains).map { prepared.keys[$0].url }))
        let missing = urls.filter { !FileManager.default.isReadableFile(atPath: $0.path) }
        for url in missing.isEmpty ? urls : missing where selection.contains(url) {
            issues[url] = Self.describe(error, for: url)
        }
    }

    private static func itemIndices(_ segments: [UnifyPlan.Segment]) -> [Int] {
        segments.flatMap { [$0.item, $0.backdropItem] }.compactMap { $0 }
    }

    // MARK: Stills

    /// Show a storyboard segment. While the draft is on screen it jumps there and keeps playing or paused;
    /// otherwise the preview shows the segment's poster frame.
    func inspect(segment index: Int) {
        guard let plan, plan.segments.indices.contains(index) else { return }
        playbackPosition.navigate()
        inspectedSegment = index
        if showsDraft, draftIsCurrent {
            seekDraft(to: plan.segments[index].start)
            return
        }
        if livePlays, let prepared, let reel = try? liveReel(for: prepared) {
            inspectTime = plan.segments[index].start
            startLive(reel, from: inspectTime)
            return
        }
        showsDraft = false
        inspect(time: plan.posterTime(for: index))
    }

    /// Move the storyboard time from the slider: the draft when it is on screen, the still otherwise.
    func scrub(to seconds: Double) {
        if showsDraft, draftIsCurrent {
            playbackPosition.navigate(inPlace: true)
            seekDraft(to: seconds)
            return
        }
        let resumes = livePlays || scrubResumeTask != nil
        if livePlays { pausePlayback() }
        inspect(time: seconds)
        playbackPosition.navigate(inPlace: true)
        guard resumes else { return }
        // Frames follow the playhead while it moves, and playback carries on once it rests.
        playing = true
        scrubResumeTask?.cancel()
        scrubResumeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            self.scrubResumeTask = nil
            self.startPlayback(from: self.inspectTime)
        }
    }

    func inspect(time seconds: Double) {
        guard let plan else { return }
        playbackPosition.navigate()
        inspectTime = min(max(0, seconds), max(0, plan.duration - 1 / Double(plan.fps)))
        if let index = inspectedSegment, plan.segments.indices.contains(index),
           !(plan.segments[index].start...plan.segments[index].end).contains(inspectTime) {
            inspectedSegment = plan.activeSegments(at: inspectTime).last?.index
        } else if inspectedSegment == nil {
            inspectedSegment = plan.activeSegments(at: inspectTime).last?.index
        }
        renderStill()
        scheduleIdlePreview()
    }

    private func renderStill() {
        stillTask?.cancel()
        guard isProjectReel, let prepared else {
            stillPending = false
            return
        }
        // Live playback has the picture, and needs the time a still would take.
        guard !livePlays || still == nil else {
            stillPending = false
            return
        }
        stillPending = true
        let time = inspectTime
        let engine = engine
        stillTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            let result: Result<CGImage?, Error>
            do {
                result = .success(try await Self.frame(prepared.sources, prepared.plan, prepared.options, at: time,
                                                       longEdge: 1600, engine: engine))
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled, let self, self.prepared?.plan == prepared.plan else { return }
            self.stillPending = false
            // The sharp still takes over from the last live picture.
            if !self.livePlays { self.showsLive = false }
            switch result {
            case let .success(image):
                // An empty frame keeps the previous still rather than blanking the preview.
                if let image { self.still = image }
                self.stillError = nil
            case let .failure(error):
                if error is CancellationError { return }
                let active = prepared.plan.activeSegments(at: time)
                self.stillError = active.compactMap(\.item).first.flatMap { item in
                    prepared.keys.indices.contains(item) ? Self.describe(error, for: prepared.keys[item].url) : nil
                } ?? FailureText.plainReason(for: error)
                self.noteFrameFailure(error, items: Self.itemIndices(active), in: prepared)
            }
        }
    }

    private func renderThumbnails(_ prepared: Prepared) {
        thumbnailTask?.cancel()
        guard isProjectReel else { return }
        let engine = engine
        let keys = UnifyPosterRenderer.cacheKeys(plan: prepared.plan, options: prepared.options,
                                               sourceFingerprints: prepared.keys.map(\.fingerprint))
        var cached: [Int: CGImage] = [:]
        for (index, key) in keys.enumerated() { cached[index] = thumbnailCache[key] }
        thumbnails = cached
        thumbnailsSettled = false
        let missing = prepared.plan.segments.filter { cached[$0.index] == nil }
        thumbnailTask = Task { [weak self] in
            defer {
                if !Task.isCancelled, let self {
                    self.thumbnailsSettled = true
                    self.objectWillChange.send()
                }
            }
            guard !missing.isEmpty, !Task.isCancelled else { return }
            let renderer: UnifyPosterRenderer
            do {
                renderer = try await UnifyPosterRenderer(sources: prepared.sources, plan: prepared.plan,
                                                        options: prepared.options, engine: engine)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError), let self else { return }
                self.noteFrameFailure(error, items: Self.itemIndices(missing), in: prepared)
                return
            }
            for segment in missing {
                guard !Task.isCancelled else { return }
                let image: CGImage?
                do {
                    image = try await renderer.poster(at: prepared.plan.posterTime(for: segment.index))
                } catch {
                    guard !Task.isCancelled, !(error is CancellationError), let self else { continue }
                    self.noteFrameFailure(error, items: Self.itemIndices([segment]), in: prepared)
                    continue
                }
                guard !Task.isCancelled, let self, let image else { continue }
                if self.thumbnailCache.count > 400 { self.thumbnailCache.removeAll() }
                self.thumbnailCache[keys[segment.index]] = image
                self.thumbnails[segment.index] = image
            }
        }
    }

    /// Whether a UI capture would show a settled Unify tab: nothing analysing or planning, and the preview frame
    /// and the first storyboard posters have arrived or failed.
    var isSettledForCapture: Bool {
        if pendingRefresh { return false }
        if case .rendering = draft { return false }
        if liveIsPreparing || playsWhenPlanned { return false }
        switch status {
        case .analyzing, .planning: return false
        case .empty: return selection.isEmpty
        case .failed: return true
        case .ready:
            guard let prepared, !stillPending, still != nil || stillError != nil else { return false }
            return thumbnailsSettled || prepared.plan.segments.prefix(6).allSatisfy { segment in
                thumbnails[segment.index] != nil || Self.itemIndices([segment]).contains { item in
                    prepared.keys.indices.contains(item) && issues[prepared.keys[item].url] != nil
                }
            }
        }
    }

    /// The Reel where `file` is on screen, as it will be exported. Nil while the plan is on its way.
    func picture(of file: URL) async -> CGImage? {
        let path = file.standardizedFileURL.path
        guard canRender, let prepared, let item = prepared.keys.firstIndex(where: { $0.url.standardizedFileURL.path == path }),
              let segment = prepared.plan.segments.first(where: { $0.item == item }) else { return nil }
        let engine = engine
        let drawing = Task.detached(priority: .userInitiated) {
            try? await Self.frame(prepared.sources, prepared.plan, prepared.options, at: prepared.plan.posterTime(for: segment.index),
                                  longEdge: 1600, engine: engine)
        }
        return await withTaskCancellationHandler { await drawing.value } onCancel: { drawing.cancel() }
    }

    private nonisolated static func frame(_ sources: [UnifySource], _ plan: UnifyPlan, _ options: UnifyOptions,
                                          at seconds: Double, longEdge: CGFloat, engine: GradeEngine) async throws -> CGImage? {
        let image = try await Unify.frame(sources: sources, plan: plan, options: options, at: seconds, engine: engine)
        try Task.checkCancellation()
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = min(1, longEdge / max(extent.width, extent.height))
        let scaled = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale)))
        let bounds = CGRect(x: 0, y: 0, width: (extent.width * scale).rounded(), height: (extent.height * scale).rounded())
        return engine.context.createCGImage(scaled, from: bounds, format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }

    // MARK: Playback

    var draftIsCurrent: Bool {
        !isStale && draft == .ready && draftSignature != nil && draftSignature == prepared?.signature
    }

    /// The full-quality preview is on screen, including one still playing after the reel changed.
    var showsMovie: Bool { showsDraft && (draftIsCurrent || draftPlaysOut) }

    /// Live playback is running, or starting.
    private var livePlays: Bool { liveIfLoaded?.isActive == true }

    /// Whether the storyboard can be played or exported: a current plan exists and no update is pending.
    var canRender: Bool { plan != nil && !isStale && !isUpdating }

    /// Play works while the reel is being worked out too: it starts as soon as that is done.
    var canTogglePlayback: Bool {
        if playing || playsWhenPlanned { return true }
        return !selection.isEmpty && !isStale && (plan != nil || isUpdating)
    }

    var isRenderingDraft: Bool {
        if case .rendering = draft { return true }
        return false
    }

    /// Play or pause, as Space and the preview's play button do. Paused, playback resumes where it stopped; from
    /// the still, it starts at the selected segment. After the reel has played to its end, and before any
    /// navigation, it starts from the beginning.
    func togglePlayback() {
        if playing || playsWhenPlanned {
            pausePlayback()
            return
        }
        guard canTogglePlayback else { return }
        if playbackRate <= 0 {
            playbackRate = 1.0
        }
        guard canRender else {
            playsWhenPlanned = true
            return
        }
        startPlayback(from: nextStart)
    }

    /// Where Play starts.
    private var nextStart: Double {
        guard let plan else { return 0 }
        var selectedStart: Double?
        if let index = inspectedSegment, plan.segments.indices.contains(index),
           plan.segments.first(where: { $0.item != nil })?.index != index {
            selectedStart = plan.segments[index].start
        }
        return playbackPosition.start(showingDraft: showsDraft && draftIsCurrent, time: inspectTime,
                                      duration: plan.duration, selectedStart: selectedStart)
    }

    private func playIfWaiting() {
        guard playsWhenPlanned, canRender else { return }
        playsWhenPlanned = false
        startPlayback(from: nextStart)
    }

    /// Play from `start`: the full-quality preview when it is current, and the shots themselves otherwise.
    private func startPlayback(from start: Double) {
        guard canRender, let prepared else {
            playing = livePlays
            return
        }
        onDraftPlay?()
        playbackPosition.navigate()
        playbackError = nil
        let rate = playbackRate > 0 ? playbackRate : 1.0
        if playbackRate != rate { playbackRate = rate }
        if draftIsCurrent {
            showsDraft = true
            seekDraft(to: start)
            player.rate = Float(rate)
            playing = true
            return
        }
        let reel: UnifyLiveReel
        do {
            reel = try liveReel(for: prepared)
        } catch {
            playbackError = FailureText.plainReason(for: error)
            return
        }
        // Someone who presses Play while a full-quality preview is being made is no longer waiting for it.
        autoplay.withdraw()
        inspectTime = start
        startLive(reel, from: start)
    }

    // MARK: Live playback

    private var live: UnifyLivePlayer {
        if let liveIfLoaded { return liveIfLoaded }
        let live = UnifyLivePlayer()
        live.loops = loopEnabled
        live.onChange = { [weak self] in self?.liveDidChange() }
        live.onTime = { [weak self] in self?.liveDidTick($0) }
        live.onStart = { [weak self] in self?.liveDidStart() }
        live.onEnd = { [weak self] in self?.playbackDidEnd() }
        live.onFailure = { [weak self] message in
            guard let self else { return }
            self.playing = false
            self.showsLive = false
            self.playbackError = message
            // Play again tries from where it stopped, not from the start.
            self.playbackPosition.navigate(inPlace: true)
            self.renderStill()
        }
        liveIfLoaded = live
        return live
    }

    /// `prepared` for live playback. Throws when it can't be played.
    private func liveReel(for prepared: Prepared) throws -> UnifyLiveReel {
        if let preparedLiveReel { return preparedLiveReel }
        let reel = try UnifyLiveReel(sources: prepared.sources, plan: prepared.plan, options: prepared.options,
                                     revisions: prepared.keys.map(\.fingerprint), engine: engine)
        preparedLiveReel = reel
        return reel
    }

    private func startLive(_ reel: UnifyLiveReel, from start: Double) {
        idlePreviewTask?.cancel()
        let live = live
        if playbackRate > 0 { live.rate = playbackRate }
        // Paused here, with the next pictures and sound still waiting.
        if live.phase == .paused, live.reel?.id == reel.id, abs(live.time - start) < 1 / Double(reel.plan.fps) {
            live.resume()
            showsLive = true
        } else {
            live.play(reel, from: start)
        }
        playing = true
        if still != nil {
            stillTask?.cancel()
            stillPending = false
        }
    }

    private func liveDidChange() {
        guard let live = liveIfLoaded else { return }
        let preparing = live.phase == .preparing
        if liveIsPreparing != preparing { liveIsPreparing = preparing }
        if liveSkipsFrames != live.skipsFrames { liveSkipsFrames = live.skipsFrames }
    }

    /// Live playback has a picture. A draft that was playing on for it can go.
    private func liveDidStart() {
        if draftPlaysOut {
            discardDraft()
        } else if showsDraft {
            showsDraft = false
        }
        showsLive = true
        playing = true
    }

    private func liveDidTick(_ seconds: Double) {
        guard showsLive, let live = liveIfLoaded, !live.isChanging, let shown = live.reel else { return }
        let time = min(max(0, seconds), shown.plan.duration)
        if abs(time - inspectTime) > 0.001 { inspectTime = time }
        // While a changed reel is being planned, the segments on screen are not these.
        guard shown.id == preparedLiveReel?.id else { return }
        let segment = shown.plan.activeSegments(at: time).last?.index
        if inspectedSegment != segment { inspectedSegment = segment }
    }

    /// Pause live playback and take its picture away, for something else to be shown.
    private func leaveLive() {
        liveIfLoaded?.pause()
        if showsLive { showsLive = false }
    }

    /// Stop live playback and let go of what it has prepared.
    private func stopLive() {
        let wasLive = livePlays || showsLive || scrubResumeTask != nil
        scrubResumeTask?.cancel()
        scrubResumeTask = nil
        liveIfLoaded?.stop()
        if showsLive { showsLive = false }
        if wasLive { playing = false }
    }

    /// Everything playback remembers about a reel that has gone.
    private func forgetPlayback() {
        playsWhenPlanned = false
        stopLive()
        liveIfLoaded?.removeCachedPhotos()
        preparedLiveReel = nil
        lastPlan = nil
        playbackError = nil
        playbackPosition.navigate()
    }

    // MARK: Transport

    /// Stops playback (cancelling any reverse shuttle) and resets playback speed to 1×.
    func stop() {
        pausePlayback()
        if playbackRate != 1.0 {
            playbackRate = 1.0
        }
    }

    /// Steps the playhead by `delta` frames on either the live draft player or the storyboard still preview.
    func stepFrames(_ delta: Int) {
        guard delta != 0, let plan, !isStale else { return }
        pausePlayback()
        let frameDuration = 1.0 / Double(max(1, plan.fps))
        let maxTime = max(0, plan.duration - frameDuration)
        let target = min(max(0, inspectTime + Double(delta) * frameDuration), maxTime)
        if showsDraft, draftIsCurrent { seekDraft(to: target) } else { inspect(time: target) }
        playbackPosition.navigate(inPlace: true)
    }

    /// Steps playback speed slower or faster along `PlaybackRates.forward`.
    func changeSpeed(by steps: Int) {
        guard steps != 0 else { return }
        let nextMagnitude = PlaybackRates.forwardStep(from: abs(playbackRate), by: steps)
        let sign = playbackRate < 0 ? -1.0 : 1.0
        playbackRate = sign * nextMagnitude
    }

    /// J / L / Shift+J / Shift+L shuttle control matching `Workspace.shuttle`.
    func shuttle(direction: Double, fast: Bool) {
        guard direction != 0, let plan, !isStale else { return }
        let rates = fast ? [4.0, 8.0] : [1.0, 1.5, 2.0, 3.0]
        let current = playing ? (playbackRate * direction) : 0
        let nextMagnitude = rates.first { $0 > current + 0.01 } ?? rates[0]
        let signedRate = direction * nextMagnitude

        if direction > 0 {
            stopReverseShuttle()
            if showsDraft, draftIsCurrent {
                if inspectTime >= plan.duration - 0.05 {
                    seekDraft(to: 0)
                }
                playbackRate = signedRate
                player.rate = Float(signedRate)
                playing = true
            } else {
                playbackRate = signedRate
                if !playing { startPlayback(from: inspectTime >= plan.duration - 0.05 ? 0 : inspectTime) }
            }
            return
        }

        // Reverse shuttle
        if showsDraft, draftIsCurrent {
            if inspectTime <= 0.05 {
                seekDraft(to: plan.duration)
            }
            let wasPlaying = playing
            playbackRate = signedRate
            if !wasPlaying {
                applyActivePlaybackRate(signedRate)
            }
        } else {
            // Live playback only runs forwards, so going back steps through stills at a pace set by the shuttle speed.
            if playing { pausePlayback() }
            playbackRate = signedRate
            let step = max(1.0 / Double(max(1, plan.fps)), nextMagnitude * 0.25)
            inspect(time: max(0, inspectTime - step))
            playbackPosition.navigate(inPlace: true)
        }
    }

    private func applyActivePlaybackRate(_ rate: Double) {
        stopReverseShuttle()
        guard showsDraft, draftIsCurrent else { return }
        if rate > 0 {
            player.rate = Float(rate)
            playing = true
            return
        }
        // Negative rate: try native AVPlayer reverse playback when supported, else step smoothly via timer task.
        let item = player.currentItem
        let nativeReverse = (rate >= -1.0 && item?.canPlayReverse == true)
            || (rate < -1.0 && item?.canPlayFastReverse == true)
        if nativeReverse {
            player.rate = Float(rate)
            if player.rate < -0.001 {
                playing = true
                return
            }
        }
        player.pause()
        playing = true
        let speedMagnitude = abs(rate)
        reverseShuttleTask = Task { [weak self] in
            var lastTick = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard !Task.isCancelled, let self, self.showsDraft, self.draftIsCurrent, let plan = self.plan else { break }
                let now = ProcessInfo.processInfo.systemUptime
                let dt = max(0.01, min(0.2, now - lastTick))
                lastTick = now
                let next = self.inspectTime - dt * speedMagnitude
                if next <= 0 {
                    if self.loopEnabled {
                        self.seekDraft(to: plan.duration)
                    } else {
                        self.seekDraft(to: 0)
                        self.stopReverseShuttle()
                        self.playing = false
                        break
                    }
                } else {
                    self.seekDraft(to: next)
                }
            }
        }
    }

    private func stopReverseShuttle() {
        reverseShuttleTask?.cancel()
        reverseShuttleTask = nil
    }

    /// Render the reel exactly as an export would, to a private file, and play it from where the reel is now.
    /// Unlike live playback it has the export's size and compression, leaves out no pictures and plays backwards.
    func renderFullQualityPreview() {
        guard canRender, !draftIsCurrent, !isRenderingDraft, let prepared else { return }
        onDraftPlay?()
        pausePlayback()
        renderDraft(prepared, from: nextStart)
    }

    private func renderDraft(_ prepared: Prepared, from start: Double) {
        discardDraft()
        idlePreviewTask?.cancel()
        let job = UUID()
        let row = jobs.start("Full-quality preview · \(options.style.title)", kind: .unify, detail: "Preparing") { [weak self] in
            self?.draftTask?.cancel()
        }
        draftJob = job
        draftRow = row
        autoplay.request(job)
        draftSignature = prepared.signature
        draftPlan = prepared.plan
        playbackClock.draftRenderFraction = 0
        draft = .rendering(0)
        draftTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.draftJob == job { self.draftJob = nil }
                self.draftTasks[job] = nil
            }
            var store: UnifyDraftStore?
            var produced: UnifyDraftStore.Draft?
            do {
                let drafts = try self.openDraftStore()
                store = drafts
                let output = drafts.newDraftURL()
                self.jobs.run(row, detail: "Rendering preview")
                let rendered = try await Unify.renderVerified(sources: prepared.sources, plan: prepared.plan,
                                                              options: prepared.options, to: output) { [weak self] fraction in
                    await self?.reportDraft(fraction, job: job)
                }
                guard let draft = try drafts.adopt(rendered.result.url, identity: rendered.identity) else {
                    throw LuttyError.message("The preview changed before it could be played. Render it again.")
                }
                produced = draft
                try Task.checkCancellation()
                guard self.draftJob == job else { throw CancellationError() }
                self.currentDraft = draft
                self.playbackClock.draftRenderFraction = nil
                self.draft = .ready
                self.jobs.finish(row, detail: "Ready to play")
                self.player.replaceCurrentItem(with: AVPlayerItem(url: draft.url))
                // Someone watching the live reel keeps it. Play uses the finished preview from then on.
                guard !self.playing else { return }
                self.showsDraft = true
                self.seekDraft(to: self.playbackPosition.inPlace ? self.inspectTime : start)
                // Play only if the user is still waiting for it; after a pause or leaving Unify the draft stays
                // ready and paused until Play.
                if self.autoplay.consume(job) {
                    let rate = self.playbackRate > 0 ? self.playbackRate : 1.0
                    if self.playbackRate != rate { self.playbackRate = rate }
                    self.player.rate = Float(rate)
                    self.playing = true
                }
            } catch {
                // Delete only a draft this job confirmed. Core removed its own files on failure, never touched an
                // occupied name, and reports anything it kept; those stay untouched.
                if let produced { store?.discard(produced) }
                let message: String?
                if let recovery = error as? UnifyDraftStore.AdoptionRecovery {
                    message = UnifyDraftStore.userMessage(for: recovery)
                } else {
                    switch UnifyInterruption.classify(error, cancelRequested: Task.isCancelled || self.draftJob != job) {
                    case .cancelled:
                        message = nil
                    case let .failed(reason):
                        message = UnifyDraftStore.userMessage(for: LuttyError.message(reason))
                    case .needsAttention:
                        message = "The preview could not be saved completely. Render it again."
                    }
                }
                self.jobs.finish(row, state: message == nil ? .cancelled : .failed, detail: message)
                if self.draftJob == job {
                    self.draftSignature = nil
                    self.draftPlan = nil
                    self.playbackClock.draftRenderFraction = nil
                    if let message { self.draft = .failed(message) } else { self.draft = .none }
                }
            }
        }
        draftTasks[job] = draftTask
    }

    // MARK: Preparing while idle

    private var idlePreviewIsAllowed: Bool {
        guard let conditions = idlePreviewConditions?() else { return false }
        let process = ProcessInfo.processInfo
        return UnifyIdlePreview(isOn: conditions.isOn, reelIsVisible: isOnScreen,
                                lowPowerMode: process.isLowPowerModeEnabled, thermalState: process.thermalState,
                                isExporting: conditions.isExporting || hasActiveExportWork).isAllowed
    }

    /// Counts the places showing the reel, since a new one appears before the old one goes.
    func previewAppeared(_ appeared: Bool) {
        screens = max(0, screens + (appeared ? 1 : -1))
        isOnScreen = screens > 0
    }

    /// Gets the reel ready to play once it has been left alone for a moment: sound levels, graded photos and the first
    /// pictures. While something rules it out, such as Low Power Mode, it looks again now and then for as long as the
    /// reel is on screen.
    func scheduleIdlePreview() {
        idlePreviewTask?.cancel()
        guard isOnScreen else { return }
        idlePreviewTask = Task { [weak self] in
            var wait = UnifyIdlePreview.delay
            while !Task.isCancelled {
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled, let self, self.isOnScreen, self.canRender, !self.playing, !self.draftIsCurrent,
                      !self.isRenderingDraft, let prepared = self.prepared else { return }
                if self.idlePreviewIsAllowed {
                    // Nobody has asked to play yet, so a reel that can't is reported when they do.
                    guard let reel = try? self.liveReel(for: prepared) else { return }
                    let live = self.live
                    // Paused where Play will start, it is ready already.
                    if live.phase == .paused, live.reel?.id == reel.id,
                       abs(live.time - self.nextStart) < 1 / Double(reel.plan.fps) { return }
                    live.prepare(reel, at: self.nextStart)
                    return
                }
                wait = .seconds(10)
            }
        }
    }

    /// Lets go of what was prepared for playback. Playback itself, and a preview somebody is waiting for, carry on.
    private func stopIdlePreview() {
        idlePreviewTask?.cancel()
        idlePreviewTask = nil
        if !livePlays, !(isOnScreen && showsLive) { stopLive() }
    }

    /// This instance's draft folder, created and locked on first use.
    private func openDraftStore() throws -> UnifyDraftStore {
        if let draftStore { return draftStore }
        let store = try UnifyDraftStore()
        draftStore = store
        return store
    }

    /// Delete the confirmed draft and release this instance's draft folder, as the app quits.
    /// Anything Lutty could not confirm stays where it is.
    func releaseDrafts() {
        stopLive()
        player.replaceCurrentItem(with: nil)
        playing = false
        if let currentDraft { draftStore?.discard(currentDraft) }
        currentDraft = nil
        draftStore?.close()
        draftStore = nil
    }

    func cancelDraft() {
        if let row = draftRow { jobs.cancel(row) }
        draftTask?.cancel()
    }

    private func reportDraft(_ fraction: Double, job: UUID) {
        guard draftJob == job else { return }
        let clamped = min(max(0, fraction), 1)
        if let existing = playbackClock.draftRenderFraction {
            if abs(clamped - existing) >= 0.005 || clamped >= 1 {
                playbackClock.draftRenderFraction = clamped
            }
        } else {
            playbackClock.draftRenderFraction = clamped
        }
        if let row = draftRow { jobs.updateFraction(row, fraction: clamped, detail: "Rendering preview") }
    }

    /// Stop and delete the draft; it no longer matches the storyboard.
    private func discardDraft() {
        stopReverseShuttle()
        if let row = draftRow { jobs.cancel(row) }
        draftJob = nil
        draftRow = nil
        draftPlan = nil
        draftPlaysOut = false
        draftTask?.cancel()
        draftTask = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let currentDraft { draftStore?.discard(currentDraft) }
        currentDraft = nil
        draftSignature = nil
        showsDraft = false
        playing = livePlays
        playbackClock.draftRenderFraction = nil
        draft = .none
    }

    /// Pause the reel. A preview still being made will not start on its own when it is ready.
    func pausePlayback() {
        let wasPlaying = playing
        autoplay.withdraw()
        stopReverseShuttle()
        playsWhenPlanned = false
        scrubResumeTask?.cancel()
        scrubResumeTask = nil
        player.pause()
        playing = false
        if draftPlaysOut { discardDraft() }
        if wasPlaying { playbackPosition.navigate(inPlace: true) }
        guard livePlays, let live = liveIfLoaded else { return }
        if showsLive, let reel = live.reel {
            // Stop on a whole frame, so the still that replaces the picture is the same one.
            let fps = Double(reel.plan.fps)
            inspectTime = min((live.time * fps + 1e-6).rounded(.down) / fps, max(0, reel.plan.duration - 1 / fps))
        }
        live.pause()
        renderStill()
    }

    private func seekPlayer(to seconds: Double) {
        guard player.currentItem != nil else { return }
        player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600), toleranceBefore: .zero,
                    toleranceAfter: .zero)
    }

    /// Move the draft to `seconds` and keep the readout and selected segment with it.
    private func seekDraft(to seconds: Double) {
        guard let plan else { return }
        let time = min(max(0, seconds), plan.duration)
        inspectTime = time
        inspectedSegment = plan.activeSegments(at: time).last?.index
        seekPlayer(to: time)
    }

    /// Follow the draft: the time readout, slider and selected segment track the player while it is on screen.
    private func playerDidTick(_ time: CMTime) {
        guard showsDraft else { return }
        let isPlaying = livePlays || reverseShuttleTask != nil || player.timeControlStatus != .paused
        if playing != isPlaying { playing = isPlaying }
        if draftPlaysOut, prepared == nil, let draftPlan, time.seconds.isFinite {
            inspectTime = min(max(0, time.seconds), draftPlan.duration)
        }
        guard draftIsCurrent, let plan, time.seconds.isFinite else { return }
        let seconds = min(max(0, time.seconds), plan.duration)
        if abs(seconds - inspectTime) > 0.001 { inspectTime = seconds }
        let segment = plan.activeSegments(at: seconds).last?.index
        if inspectedSegment != segment { inspectedSegment = segment }
    }

    /// At the end the preview returns to the last photo or clip's poster rather than the end card or a black frame,
    /// and the next play starts from the beginning. When `loopEnabled` is on, seamlessly loops from 0 at `playbackRate`.
    private func draftDidPlayToEnd() {
        stopReverseShuttle()
        if draftPlaysOut {
            // Live playback of the changed reel takes over if it is on its way. Otherwise this was the end.
            if !livePlays {
                discardDraft()
                playbackPosition.reachEnd()
            }
            return
        }
        if loopEnabled, showsDraft, draftIsCurrent {
            let rate = playbackRate > 0 ? playbackRate : 1.0
            if playbackRate != rate { playbackRate = rate }
            seekDraft(to: 0)
            player.rate = Float(rate)
            playing = true
            return
        }
        playbackDidEnd()
    }

    private func playbackDidEnd() {
        playing = false
        showsDraft = false
        seekPlayer(to: 0)
        guard let plan else { return }
        if let last = plan.segments.last(where: { $0.item != nil }) ?? plan.segments.last {
            inspect(segment: last.index)
        }
        playbackPosition.reachEnd()
    }

    // MARK: Export

    var hasActiveExport: Bool { exports.contains { $0.state.isActive } }

    /// How long a running export has left, once that is clear.
    func timeLeft(for export: UUID) -> TimeInterval? {
        exportTimes[export]?.remaining(at: ProcessInfo.processInfo.systemUptime)
    }

    /// Told about one export: once when it is queued (`preparing`) or refused (`failed`), and once when it ends
    /// (`completed`, `cancelled` or `failed`). The guided tutorial uses it to wait for the reel.
    typealias ExportObserver = @MainActor (Export) -> Void

    /// Ask where to save the reel, then queue the export. `observer` hears about the export this call starts,
    /// or about its refusal; nothing is reported when the save panel or the replace prompt is cancelled.
    func chooseExportDestination(defaultFolder: URL?, observer: ExportObserver? = nil) {
        let panel = NSSavePanel()
        panel.title = "Export Reel"
        panel.prompt = "Export"
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(options.style.title.replacingOccurrences(of: " / ", with: "-")) Reel.mp4"
        panel.directoryURL = defaultFolder ?? URL.moviesDirectory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let destination = (url.pathExtension.lowercased() == "mp4" ? url : url.appendingPathExtension("mp4"))
            .standardizedFileURL
        // The panel's replace prompt ran before Lutty could observe the file, and may have been about a name
        // without the extension. Observe the exact final path once and confirm that observation: the user
        // authorizes replacing only the file described, by identity. Nothing there authorizes nothing, so a
        // file that appears later is never replaced; a path that cannot be checked is not treated as empty.
        switch UnifyDestination.check(destination) {
        case .missing:
            export(to: destination, authorizing: .newFile, observer: observer)
        case let .unreadable(reason):
            refuseExport(destination, reason, observer: observer)
        case .otherItem:
            refuseExport(destination, "\(destination.lastPathComponent) is not a regular file and cannot be replaced.",
                         observer: observer)
        case let .regularFile(observed):
            let prompt = observed.replacementPrompt(for: destination)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = prompt.title
            alert.informativeText = prompt.detail
            alert.addButton(withTitle: "Cancel")
            let replace = alert.addButton(withTitle: "Replace")
            replace.hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            export(to: destination, authorizing: .replacing(observed.identity), observer: observer)
        }
    }

    /// What the user authorized for a destination.
    private enum Authorization {
        /// Create a new file only; an existing item is never replaced.
        case newFile
        /// Replace only this exact file, confirmed in a prompt that described it.
        case replacing(UnifyFileIdentity)
    }

    /// Render the current storyboard at full size to `destination` as a background job. This entry point
    /// never prompts, so it only ever creates a new file: an existing item makes it fail without touching
    /// anything. Replacing a file requires `chooseExportDestination`, which confirms the exact file.
    func export(to destination: URL, observer: ExportObserver? = nil) {
        let target = destination.standardizedFileURL
        switch UnifyDestination.check(target) {
        case .missing:
            export(to: target, authorizing: .newFile, observer: observer)
        case let .unreadable(reason):
            refuseExport(target, reason, observer: observer)
        case .otherItem, .regularFile:
            refuseExport(target, "\(target.lastPathComponent) already exists. Choose Export to confirm replacing it.", observer: observer)
        }
    }

    private func refuseExport(_ destination: URL, _ message: String, observer: ExportObserver? = nil) {
        let refused = Export(id: UUID(), job: UUID(), destination: destination.standardizedFileURL, state: .failed(message))
        exports.insert(refused, at: 0)
        trimExportHistory()
        noteOutcome(refused)
        observer?(refused)
    }

    /// Keep at most 12 rows by dropping the oldest finished ones; running exports are never dropped.
    private func trimExportHistory() {
        exports = UnifyExportHistory.trimmed(exports, limit: 12) { $0.state.isActive }
    }

    private func export(to destination: URL, authorizing authorization: Authorization, observer: ExportObserver? = nil) {
        let target = destination.standardizedFileURL
        func refuse(_ message: String) { refuseExport(target, message, observer: observer) }
        let authorized: UnifyFileIdentity?
        switch authorization {
        case .newFile: authorized = nil
        case let .replacing(identity): authorized = identity
        }
        if exports.contains(where: { $0.state.isActive && $0.destination == target }) {
            return refuse("Another reel export is already writing this file.")
        }
        guard !isStale else {
            return refuse("The reel is out of date. Fix the problem shown under the preview, then export again.")
        }
        let snapshot = snapshot()
        guard !snapshot.sources.isEmpty else { return }
        let replacementFiles = snapshot.sources.flatMap { source in
            source.grade.pictureReplacements.map(\.sourceURL)
                + source.grade.audio.voiceReplacements.map(\.sourceURL)
        }
        let protected = snapshot.sources.map(\.url) + replacementFiles + [snapshot.options.audio.soundtrack].compactMap { $0 }
        if let authorized, protected.contains(where: {
            $0.standardizedFileURL == target || UnifyFileIdentity.resolved($0) == authorized
        }) {
            return refuse("\(target.lastPathComponent) is used by this video and cannot be replaced.")
        }
        stopIdlePreview()
        let id = UUID()
        let job = jobs.start("Reel · \(target.lastPathComponent)", kind: .unify, detail: "Preparing") { [weak self] in
            self?.exportTasks[id]?.cancel()
        }
        let queued = Export(id: id, job: job, destination: target)
        let action = queued.action
        exports.insert(queued, at: 0)
        trimExportHistory()
        if let observer {
            exportObservers[id] = observer
            observer(queued)
        }
        exportTasks[id] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.exportTasks[id] = nil
                self.scheduleIdlePreview()
            }
            let outcome: UnifyExportOutcome
            let prepared: Prepared
            do {
                if let current = self.prepared, current.signature == snapshot.signature {
                    prepared = current
                } else {
                    prepared = try await self.prepare(snapshot, reporting: false)
                }
                self.updateExport(id) { $0.state = .rendering }
                self.jobs.run(job, detail: "Rendering")
                outcome = try await Unify.export(sources: prepared.sources, plan: prepared.plan, options: prepared.options,
                                                 to: target, authorized: authorized) { [weak self] fraction in
                    await self?.reportExport(id, job: job, fraction: fraction)
                }
            } catch {
                // Anything that may remain on disk is reported with its location and reason, ahead of a
                // cancellation, so "Cancelled" never hides it. A file-system failure keeps its reason even when a
                // cancellation was pending. Otherwise core removed only its own staged files and never moved the
                // destination.
                switch UnifyInterruption.classify(error, cancelRequested: Task.isCancelled, destination: target) {
                case .cancelled:
                    self.updateExport(id) { $0.state = .cancelled }
                    self.jobs.finish(
                        job,
                        state: .cancelled,
                        attachment: ActivityAttachment(),
                        actions: ActivityRowActions(onDismiss: { [weak self] in self?.dismissExport(id) })
                    )
                case let .failed(message):
                    self.updateExport(id) { $0.state = .failed(message) }
                    self.jobs.finish(
                        job,
                        state: .failed,
                        detail: message,
                        attachment: ActivityAttachment(),
                        actions: ActivityRowActions(onDismiss: { [weak self] in self?.dismissExport(id) }),
                        namesReason: error is DeliveryFault,
                        failedAction: action
                    )
                case let .needsAttention(message, url):
                    let remainingURL = url.standardizedFileURL
                    self.updateExport(id) {
                        $0.state = .failed(message)
                        $0.remaining = remainingURL
                    }
                    self.jobs.finish(
                        job,
                        state: .failed,
                        detail: message,
                        remaining: remainingURL,
                        attachment: ActivityAttachment(remainingFileURL: remainingURL),
                        actions: ActivityRowActions(
                            onShowRemaining: {
                                NSWorkspace.shared.activateFileViewerSelecting([remainingURL])
                            },
                            onDismiss: { [weak self] in self?.dismissExport(id) }
                        ),
                        failedAction: action
                    )
                }
                return
            }
            // Published. A cancellation arriving after this point is too late to undo, so report success.
            // A movie saved under another name is still a finished export: say where it went and why.
            let summary = Self.summary(outcome.result)
            let saved = outcome.result.url.standardizedFileURL
            self.onSharedReel?(prepared.sources, prepared.options, saved)
            let byteSize: Int64? = outcome.result.fileSize > 0
                ? outcome.result.fileSize
                : (try? saved.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            let canSave = PhotosWorkspace.canSave(saved)
            let attachment = ActivityAttachment(
                byteSize: byteSize,
                resultCount: 1,
                canSaveToPhotos: canSave
            )
            let actions = ActivityRowActions(
                onReveal: {
                    if FileManager.default.fileExists(atPath: saved.path) {
                        NSWorkspace.shared.activateFileViewerSelecting([saved])
                    }
                },
                onShare: {
                    let shareable = ShareButton.shareableOutputs(finished: true, outputs: [saved])
                    guard !shareable.isEmpty else { return }
                    ShareButton.present(urls: shareable)
                },
                onSaveToPhotos: canSave ? { [weak self] in
                    guard let self else { return }
                    self.photosSaver.save(
                        saved,
                        exportID: id,
                        albumName: LuttySettings.shared.photosDestinationAlbum,
                        jobs: self.jobs
                    )
                } : nil,
                onCopyPath: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(saved.path, forType: .string)
                },
                onDismiss: { [weak self] in self?.dismissExport(id) }
            )
            let delivered = DeliveredFile(url: saved, record: outcome.result.delivery)
            self.updateExport(id) {
                $0.state = .completed
                $0.fraction = 1
                $0.summary = summary
                $0.delivery = delivered
                if saved != target {
                    $0.savedTo = saved
                    $0.notice = outcome.redirected ?? "Saved as \(saved.lastPathComponent)."
                }
            }
            let detail = saved != target ? "Saved as \(saved.lastPathComponent) · \(summary)" : summary
            self.jobs.finish(
                job,
                detail: detail,
                outputURL: saved,
                attachment: attachment,
                actions: actions,
                deliveries: [delivered]
            )
        }
    }

    /// True while an export or draft render is running or still cleaning up.
    var hasActiveWork: Bool { !exportTasks.isEmpty || !draftTasks.isEmpty }
    var hasActiveExportWork: Bool { !exportTasks.isEmpty }
    var hasActiveDraftWork: Bool { !draftTasks.isEmpty }

    /// Cancel every export and draft and await the final job notifications before releasing the drafts.
    func cancelAllWork() async {
        for export in exports where export.state.isActive { cancelExport(export.id) }
        if let row = draftRow { jobs.cancel(row) }
        let running = Array(exportTasks.values) + Array(draftTasks.values)
        for task in running { task.cancel() }
        for task in running { await task.value }
        releaseDrafts()
    }

    func cancelExport(_ id: UUID) {
        guard let export = exports.first(where: { $0.id == id }), export.state.isActive else { return }
        jobs.cancel(export.job)
        exportTasks[id]?.cancel()
    }

    func dismissExport(_ id: UUID) {
        if let export = exports.first(where: { $0.id == id }), case .failed = export.state { onSuccess?(export.action) }
        exports.removeAll { $0.id == id && !$0.state.isActive }
    }

    private func reportExport(_ id: UUID, job: UUID, fraction: Double) {
        if let index = exports.firstIndex(where: { $0.id == id }),
           abs(fraction - exports[index].fraction) >= 0.005 || fraction >= 1.0 {
            exportTimes[id, default: ExportTimeEstimate()].record(fraction, at: ProcessInfo.processInfo.systemUptime)
            updateExport(id) { $0.fraction = fraction }
        }
        jobs.updateFraction(job, fraction: fraction, detail: "Rendering")
    }

    private func updateExport(_ id: UUID, _ change: (inout Export) -> Void) {
        guard let index = exports.firstIndex(where: { $0.id == id }) else { return }
        change(&exports[index])
        let export = exports[index]
        guard !export.state.isActive else { return }
        exportTimes[id] = nil
        noteOutcome(export)
        if let observer = exportObservers.removeValue(forKey: id) { observer(export) }
    }

    /// The failure is now shown beside Export, so the status bar no longer needs to.
    func exportFailureShown(_ export: Export) { onFailureShown?(export.action) }

    private func noteOutcome(_ export: Export) {
        switch export.state {
        case let .failed(message):
            guard showsExportResult?() != true else { return }
            onFailure?(FailureText(doing: export.action, unaffected: "Your reel is unchanged.", reason: message))
        case .completed: onSuccess?(export.action)
        case .preparing, .rendering, .cancelled: break
        }
    }

    private static func summary(_ result: UnifyResult) -> String {
        let size = ByteCountFormatter.string(fromByteCount: result.fileSize, countStyle: .file)
        return "\(result.width)×\(result.height) · \(UnifyFormat.duration(result.duration)) · " +
            (result.hasAudio ? "with audio" : "silent") + " · \(size)"
    }
}

/// Project mount/teardown hooks (Plan 101.2). In this file so they can reuse `UnifyWorkspace`'s private
/// history, caches, and draft plumbing without widening their access.
extension UnifyWorkspace {
    /// Loads a project's persisted `unify.json` without recording an undo step, an Automation step, or a
    /// sidecar-save notification. Planning refreshes immediately against the new selection and options.
    func loadFromProject(_ state: ProjectUnifyState) {
        pausePlayback()
        stopEditForMe()
        editForMePool = nil
        editForMeCandidates = []
        pendingInspectedSegment = nil
        // Closed before its first media set the shape, so it still does.
        startedEmpty = state.canvasFollowsMedia
        offersCanvasChoice = state.canvasFollowsMedia && state.commit.files.isEmpty
        clearHoverPreview()
        applyingCommit = true
        defer { applyingCommit = false }
        history = UnifyHistory()
        if state.canvasFollowsMedia { history.beginNewReel() }
        selection = state.commit.files
        options = state.commit.options
        issues = [:]
        soundtrackIssue = nil
        forgetPlayback()
        inspectedSegment = nil
        inspectTime = 0
        scheduleRefresh(after: .zero)
    }

    /// Files have been relinked, so the reel and every step to undo use the new ones. That is no step of its own.
    func relink(_ moves: ProjectPathRemap) {
        func moved(_ state: UnifyCommit) -> UnifyCommit { (try? moves.updated(state)) ?? state }
        history.relink(moved)
        stopEditForMe(saying: isEditingForMe ? Self.editForMeStopped : editForMeNotice)
        editForMePool = editForMePool.map { moved(UnifyCommit(files: $0, options: UnifyOptions())).files }
        editForMeCandidates = []
        pendingInspectedSegment = nil
        if let stashed = stashedTutorialReel {
            let state = moved(UnifyCommit(files: stashed.selection, options: stashed.options))
            var history = stashed.history
            history.relink(moved)
            stashedTutorialReel = (selection: state.files, options: state.options, history: history)
        }
        let relinked = moved(commit)
        guard relinked != commit else { return }
        restore(relinked)
        onStateChanged?()
    }

    var canvasFollowsMedia: Bool { history.canvasFollowsMedia }

    /// Starts a new Reel project upright. Its first media sets the shape unless someone picks one before that.
    /// Projects that already exist keep theirs.
    func beginNewReel() {
        guard selection.isEmpty else { return }
        applyingCommit = true
        options.canvas = .newProject
        applyingCommit = false
        history.beginNewReel()
        startedEmpty = true
        offersCanvasChoice = true
    }

    /// The shape picked while the reel was still empty.
    func chooseCanvas(_ canvas: UnifyOptions.Canvas) {
        options.canvas = canvas
        // Picking the shape it already has changes nothing, but settles it all the same.
        history.keepCanvas()
    }

    /// Deterministic project-switch teardown: pauses the draft player, cancels planning, thumbnail, still,
    /// hover, draft, shuttle, and export work, then clears the selection, storyboard, history, issues, and
    /// export rows so nothing from the previous project can render or export in the next one.
    func resetForProjectSwitch() {
        settledCanvas = nil
        pausePlayback()
        for export in exports where export.state.isActive {
            cancelExport(export.id)
        }
        refreshTask?.cancel()
        refreshTask = nil
        thumbnailTask?.cancel()
        thumbnailTask = nil
        stillTask?.cancel()
        stillTask = nil
        hoverPreviewTask?.cancel()
        hoverPreviewTask = nil
        draftTask?.cancel()
        draftTask = nil
        stopReverseShuttle()
        idlePreviewTask?.cancel()
        idlePreviewTask = nil
        stopEditForMe()
        editForMePool = nil
        editForMeCandidates = []
        pendingInspectedSegment = nil
        discardDraft()
        startedEmpty = false
        offersCanvasChoice = false
        applyingCommit = true
        selection = []
        options = UnifyOptions()
        applyingCommit = false
        history = UnifyHistory()
        publish(nil)
        pendingRefresh = false
        status = .empty
        inspectedSegment = nil
        inspectTime = 0
        still = nil
        stillError = nil
        clearHoverPreview()
        issues = [:]
        soundtrackIssue = nil
        isStale = false
        exports = []
        forgetPlayback()
        items = [:]
        cachedCameraClocks = currentCameraClocks
        speechMeasuredKeys = []
        knownMomentsCheckedKeys = []
        itemUse = [:]
        soundtracks = [:]
        validatedSoundtrack = nil
        thumbnailCache = [:]
        player.pause()
        player.replaceCurrentItem(with: nil)
        // Setting `options` above schedules one last refresh; the next project plans from its own state.
        refreshTask?.cancel()
        refreshTask = nil
        pendingRefresh = false
    }
}

@MainActor
extension Workspace {
    /// Files Edit for Me uses when the reel is empty: the library selection when any files are selected,
    /// otherwise every file shown in the library.
    var unifyEditForMePool: [URL] {
        if !unify.selection.isEmpty { return unify.selection }
        let visible = unifyVisibleMedia
        if !batchSelection.isEmpty {
            let ordered = visible.filter { batchSelection.contains($0) }
            if !ordered.isEmpty { return ordered }
        }
        return visible
    }

    /// Files Swap Shot may pull in when they aren't already in the reel. Rejects are left out.
    var unifySwapPool: [URL] {
        unifyVisibleMedia.filter { workflow.mark(for: $0) != .reject }
    }

    /// What the project knows about `urls`. Stars nobody has read are left unknown, so Edit for Me looks them up. Camera
    /// tags are read first, because a clip's input decides which of its analyses apply.
    func unifyEditForMeEvidence(for urls: [URL]) async -> [String: UnifyEditEvidence] {
        let changed = await PreviewMedia.CameraLogTags.shared.inspect(videosAwaitingCameraTags(urls))
        if !changed.isEmpty { cameraTagsChanged(changed) }
        var result: [String: UnifyEditEvidence] = [:]
        for url in urls {
            let mark = workflow.mark(for: url)
            let stars = cameraFacts(url).map { mark.stars(camera: max($0.stars, cameraStars(of: url))) }
            result[url.standardizedFileURL.path] = UnifyEditEvidence(mark: mark, stars: stars, moments: clipMoments(for: url))
        }
        return result
    }

    func runUnifyEditForMe() {
        LuttySectionRegistry.open("unify.reel")
        unify.editForMe(candidates: unifyEditForMePool)
    }
}

enum UnifyFormat {
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "–" }
        if seconds < 60 { return String(format: "%.1f s", seconds) }
        let whole = Int(seconds.rounded())
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    static func seconds(_ value: Double) -> String { String(format: "%.1f s", value) }

    /// "1 photo", "3 photos".
    static func count(_ value: Int, _ noun: String) -> String { "\(value) \(noun)\(value == 1 ? "" : "s")" }

    /// Undo labels are stored in recorded workflows with their old "Unify" name. People see "Reel".
    static func reelWording(_ label: String) -> String { label.replacingOccurrences(of: "Unify", with: "Reel") }

    /// Count of photo/video shots in a plan (Title and End cards are never numbered as shots, per O-2).
    static func shotCount(in plan: UnifyPlan) -> Int {
        plan.segments.count(where: { $0.kind == .photo || $0.kind == .clip })
    }

    /// 1-based shot number for a photo/video segment, or nil for Title and End cards (O-2).
    static func shotNumber(for segment: UnifyPlan.Segment, in segments: [UnifyPlan.Segment]) -> Int? {
        guard segment.kind == .photo || segment.kind == .clip else { return nil }
        var count = 0
        for candidate in segments {
            if candidate.kind == .photo || candidate.kind == .clip { count += 1 }
            if candidate.index == segment.index { return count }
        }
        return nil
    }
}

extension UnifyOptions.Canvas {
    /// Human-readable destination canvas label for the Format picker (UX-045, O-7, UXP-15).
    var destinationTitle: String {
        switch self {
        case .landscape1080: "Landscape 16:9 · YouTube"
        case .landscape4K: "Landscape 16:9 · YouTube 4K"
        case .portrait1080: "Instagram Reel 9:16"
        case .square1080: "Square 1:1 · Social"
        case .portrait4x5: "Portrait 4:5 · Feed"
        }
    }

    /// The shape in one word, for the choice in an empty reel.
    var shapeName: String {
        switch self {
        case .landscape1080, .landscape4K: "Wide"
        case .portrait1080: "Vertical"
        case .square1080: "Square"
        case .portrait4x5: "Portrait"
        }
    }

    var shapeRatio: String {
        switch self {
        case .landscape1080, .landscape4K: "16:9"
        case .portrait1080: "9:16"
        case .square1080: "1:1"
        case .portrait4x5: "4:5"
        }
    }

    var shapeUse: String {
        switch self {
        case .landscape1080, .landscape4K: "Fills a TV, a computer screen or a YouTube player."
        case .portrait1080: "Fills a phone held upright, as Reels, Shorts and TikTok do."
        case .square1080: "Takes the same room in a feed whichever way the phone is held."
        case .portrait4x5: "The tallest shape an Instagram feed shows in full."
        }
    }

    /// Concise destination label for section summaries and the Reel consequence line.
    var shortDestinationTitle: String {
        switch self {
        case .landscape1080: "Landscape 16:9 1080p"
        case .landscape4K: "Landscape 16:9 4K"
        case .portrait1080: "Instagram Reel 9:16"
        case .square1080: "Square 1:1"
        case .portrait4x5: "Portrait 4:5"
        }
    }
}
