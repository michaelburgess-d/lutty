import AppKit
import AVFoundation
import Combine
import CoreImage
import LuttyCore
import SwiftUI

/// What the Multi preview shows (plan 56). Multi is a view: it changes no edits and records nothing.
@MainActor
extension Workspace {
    /// The selection in library order: the files the filters show first, then selected files they hide.
    var multiPreviewFiles: [URL] {
        LibrarySelection.ordered(batchSelection, shown: visibleMedia, library: media)
    }

    /// Active single-canvas tools (crop, retouch, brush, depth/cinematic focus picking, depth-mask picking,
    /// and text overlay editing) need one canvas, so they show Single until they end (`B-B4`).
    var singleCanvasToolActive: Bool {
        cropEditing
            || retouchEditing
            || brushEditing
            || depthSession.isPickingFocus
            || depthSession.depthMaskPickLayerID != nil
            || depthSession.cinematicFocus.isPickingSubject
            || (page == .text && selectedTextOverlay != nil)
    }

    /// Multi leaves out a current file that is not selected, so the preview shows it alone instead.
    var currentIsSelected: Bool {
        selection.map(batchSelection.contains) ?? true
    }

    /// True when the shared preview shows the Multi grid instead of the Viewer.
    var multiPreviewEffective: Bool {
        MultiPreviewLayout.isEffective(arrangement: layout.arrangement, fileCount: batchSelection.count,
                                       singleCanvasToolActive: singleCanvasToolActive,
                                       currentIsSelected: currentIsSelected)
    }

    /// True when Multi Preview is chosen with fewer than two selected items (0 or 1) and no single-canvas
    /// tool is active, so the stage renders the explicit black instructional screen (`IDEAS #7`).
    var showsMultiNeedsSelectionScreen: Bool {
        MultiPreviewLayout.needsSelectionScreen(
            arrangement: layout.arrangement,
            fileCount: multiPreviewFiles.count,
            singleCanvasToolActive: singleCanvasToolActive
        )
    }

    /// Whether the controls row says why Multi shows Single. Not while the stage itself says it.
    var showsMultiReasonRow: Bool {
        layout.arrangement == .multi && !multiPreviewEffective && !showsMultiNeedsSelectionScreen
    }

    /// Why Multi, chosen, shows Single: the note in the preview's controls row, and the Multi icon's tooltip.
    var multiPreviewSingleReason: String {
        if batchSelection.count < 2 { return "Select two or more files for Multi" }
        if singleCanvasToolActive { return "Single while editing on one canvas" }
        if !currentIsSelected { return "Showing the current file alone: it isn't selected." }
        return "Single while editing on one canvas"
    }
}

/// One cell of the Multi preview: a file's committed grade at cell size and, for a video, its own player, time
/// and audio band. `MultiPreviewModel` creates the cells on the current page, drives them and tears them down.
@MainActor
final class MultiPreviewCellModel: ObservableObject {
    let url: URL
    let isVideo: Bool

    @Published fileprivate(set) var image: CGImage?
    @Published fileprivate(set) var failure: String?
    /// Native width-over-height aspect of the cell's media, used by `MultiPreviewLayout.dominantAspect` (`UX-032`).
    @Published fileprivate(set) var contentAspect: CGFloat?
    /// The cell is playing, on its own or with the transport. The model republishes too, for Play Page.
    @Published fileprivate(set) var playing = false {
        didSet { if oldValue != playing { onPlayingChanged?() } }
    }
    fileprivate var onPlayingChanged: (() -> Void)?
    /// Edited timeline time shown, for the scrub bar.
    @Published fileprivate(set) var time = 0.0
    @Published fileprivate(set) var duration = 0.0
    fileprivate var sourceDuration = 0.0
    fileprivate var appliedReelCover: ReelCover?
    @Published fileprivate(set) var waveform: StereoWaveform?
    /// The cell's audio is routed to the speakers (whichever player plays it).
    @Published fileprivate(set) var audible = false
    /// The user chose this cell's audio with its speaker button.
    @Published fileprivate(set) var audioChosen = false

    // Grade: the prepared committed grade and the fingerprint it was prepared for.
    fileprivate var grade: Grade?
    fileprivate var fingerprint: Data?
    fileprivate var requestedFingerprint: Data?
    fileprivate var prepareTask: Task<Void, Never>?

    // Rendering: the latest frame wanted, and whether one is in flight.
    fileprivate var renderSize = CGSize.zero
    fileprivate var pendingRequest: (request: MultiPreviewCell.Request, key: MultiPreviewFrameKey?)?
    fileprivate var rendering = false

    // Still
    fileprivate var still: (image: CIImage, scale: CGFloat, input: InputProfile, lensCorrection: Bool)?
    fileprivate var stillTask: Task<Void, Never>?

    // Video
    fileprivate var player: AVPlayer?
    fileprivate var output: AVPlayerItemVideoOutput?
    fileprivate var geometry: VideoFrameGeometry?
    fileprivate var hasHDRTransfer = false
    /// Keeps a prepared MKV remux from cache eviction while the cell plays it.
    fileprivate var prepared: MediaFormats.PreparedVideo?
    fileprivate var retimedCarrier: RetimedPlaybackCarrier?
    fileprivate var timeline: TimelineEdits?
    fileprivate var segments: [TimelineSegment] = []
    fileprivate var loadTask: Task<Void, Never>?
    fileprivate var waveformTask: Task<Void, Never>?
    fileprivate var endObservation: NSObjectProtocol?
    fileprivate var lastPixels: CVPixelBuffer?
    fileprivate var frameTime: Double?
    fileprivate var frameCMTime: CMTime?
    fileprivate var inGap = false
    fileprivate var awaitingFrame = false
    fileprivate var awaitingSince: CFTimeInterval = 0
    fileprivate var seekInFlight = false
    fileprivate var queuedSeek: (seconds: Double, precise: Bool)?
    fileprivate var lastSeekTarget: Double?
    /// Playing from its own button rather than the transport.
    fileprivate var ownPlayback = false
    /// Paused and seeking to the transport's time as it moves (`MultiPreviewCell.Transport.follow`).
    fileprivate var following = false

    // Audio edits, attached as the workspace's player attaches them while the cell is heard.
    fileprivate var audioEdits: AudioEdits?
    /// The shot volumes set with `audioEdits`.
    fileprivate var audioLevels = ShotLevels.none
    fileprivate var audioSession: AudioEditing.PlaybackSession?
    fileprivate var audioTask: Task<Void, Never>?
    fileprivate var loudness: AudioEditing.LoudnessAnalysis?

    init(url: URL) {
        self.url = url
        isVideo = GradeEngine.isVideo(url)
    }

    var name: String { url.itemName }

    fileprivate var isMoving: Bool { (player?.rate ?? 0) != 0 }

    fileprivate func tearDown() {
        prepareTask?.cancel()
        stillTask?.cancel()
        waveformTask?.cancel()
        resetVideo()
        still = nil
        pendingRequest = nil
    }

    fileprivate func resetVideo() {
        loadTask?.cancel()
        loadTask = nil
        audioTask?.cancel()
        audioTask = nil
        audioEdits = nil
        audioLevels = .none
        audioSession = nil
        loudness = nil
        if let endObservation { NotificationCenter.default.removeObserver(endObservation) }
        endObservation = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        output = nil
        geometry = nil
        hasHDRTransfer = false
        prepared = nil
        retimedCarrier = nil
        timeline = nil
        segments = []
        sourceDuration = 0
        appliedReelCover = nil
        lastPixels = nil
        frameTime = nil
        frameCMTime = nil
        inGap = false
        awaitingFrame = false
        seekInFlight = false
        queuedSeek = nil
        lastSeekTarget = nil
        ownPlayback = false
        following = false
        playing = false
    }
}

/// The Multi preview's cells on the current page, their players and audio routing (plan 56).
///
/// Each cell renders its file's committed grade with `MultiPreviewCell`, the viewer's recipe at cell size, on a
/// background queue with at most `maxConcurrentRenders` frames in flight; each cell keeps only its latest wanted
/// frame. Paused frames are cached by file, grade fingerprint, time and size. A video cell has its own `AVPlayer`
/// with an `AVPlayerItemVideoOutput`, so there are never more live decoders than cells on a page (at most nine);
/// players are torn down when their cell leaves the page or Multi ends.
///
/// The tray's transport drives every video cell through the hooks in WorkspacePlayback.swift. The current file's
/// own player stays the audio source by default; cell players are muted unless their speaker routes audio to them.
@MainActor
final class MultiPreviewModel: ObservableObject {
    static let maxConcurrentRenders = 3
    /// How often a playing or settling cell is polled while no display drives it.
    static let pullInterval: Duration = .milliseconds(33)

    unowned let workspace: Workspace
    private lazy var engine = GradeEngine()
    private let renderQueue = DispatchQueue(label: "Lutty.MultiPreview.Render", qos: .userInitiated,
                                            attributes: .concurrent)

    @Published private(set) var cells: [URL: MultiPreviewCellModel] = [:]
    @Published private(set) var audio = MultiPreviewAudio()
    private(set) var isActive = false
    /// The files on the page, in order.
    private var files: [URL] = []
    private var cellSize = CGSize.zero
    private var videoCellSize = CGSize.zero
    private var cache = MultiPreviewFrameCache<CGImage>(capacity: 18)
    private var preparedGrades: [URL: (fingerprint: Data, grade: Grade)] = [:]
    private var inFlight = 0
    private var pullTask: Task<Void, Never>?
    private var displayLink: CADisplayLink?
    /// A refresh of the current file's cell is already queued for this turn of the main loop.
    private var currentRefreshQueued = false
    /// The transport's last time, which new cells start at.
    private var transportTime = 0.0
    private var watches: Set<AnyCancellable> = []
    private var occlusionObservation: NSObjectProtocol?
    private weak var window: NSWindow?
    private var windowVisible = true
    /// Multi preview views on screen; Multi ends when the last one goes.
    private var appearances = 0
    /// Set while reading grades, whose bookkeeping can republish the workspace, so that does not read them again.
    private var readingGrades = false
    /// Last applied Multi presentation style and Profile Grid aspect for round-trip resync.
    private var lastMultiStyle: MultiPreviewStyle = .compare
    private var lastProfileGridAspect: ProfileGridAspect = .threeByFour

    init(workspace: Workspace) {
        self.workspace = workspace
    }

    deinit {
        let id = ObjectIdentifier(self)
        Task { @MainActor in
            AnalysisPlaybackTracker.shared.setActive(false, for: .multiPreview(id))
        }
    }

    private func syncMultiPreviewPlaybackWithScheduler() {
        AnalysisPlaybackTracker.shared.setActive(pagePlaying, for: .multiPreview(ObjectIdentifier(self)))
    }

    // MARK: Page

    /// Shows `files` (the current page, in order) in cells of `size` pixels. Starts Multi on first use.
    /// When `videoCellSize` is supplied, video cells render to that size so their dedicated bottom playback bar
    /// never clips or shrinks the video frame (`IDEAS #8`).
    func update(files newFiles: [URL], cellSize size: CGSize, videoCellSize: CGSize? = nil) {
        let activating = !isActive
        if activating { activate() }
        let resolvedVideoSize = videoCellSize ?? size
        for (url, cell) in cells where !newFiles.contains(url) {
            cell.tearDown()
            cells[url] = nil
        }
        for url in newFiles where cells[url] == nil {
            let cell = MultiPreviewCellModel(url: url)
            cell.renderSize = cell.isVideo ? resolvedVideoSize : size
            cell.onPlayingChanged = { [weak self] in
                self?.objectWillChange.send()
                self?.syncMultiPreviewPlaybackWithScheduler()
            }
            cells[url] = cell
        }
        files = newFiles
        syncMultiPreviewPlaybackWithScheduler()
        audio.keep(Set(newFiles))
        if size != cellSize || resolvedVideoSize != self.videoCellSize {
            cellSize = size
            self.videoCellSize = resolvedVideoSize
            for cell in cells.values {
                let targetSize = cell.isVideo ? resolvedVideoSize : size
                if cell.renderSize != targetSize {
                    cell.renderSize = targetSize
                    renderLatest(cell)
                }
            }
        }
        if !activating {
            layoutStyleChanged()
        }
        refreshGrades()
        applyAudio()
        if activating { transportTime = workspace.isVideo ? workspace.playhead : 0 }
    }

    func viewAppeared() {
        appearances += 1
    }

    /// The last Multi preview view left the screen: end Multi.
    func viewDisappeared() {
        appearances = max(0, appearances - 1)
        if appearances == 0 { deactivate() }
    }

    /// Ends Multi: tears down every cell and its player and gives the audio back to the current file.
    func deactivate() {
        guard isActive else { return }
        isActive = false
        watches.removeAll()
        if let occlusionObservation { NotificationCenter.default.removeObserver(occlusionObservation) }
        occlusionObservation = nil
        stopPulling()
        for cell in cells.values { cell.tearDown() }
        cells = [:]
        files = []
        syncMultiPreviewPlaybackWithScheduler()
        cache.removeAll()
        preparedGrades = [:]
        workspace.displayedFrameStamp = nil
        workspace.gapFrame = false
        workspace.lastFrameTime = nil
        workspace.updatePlayerMute()
    }

    private func activate() {
        isActive = true
        lastMultiStyle = workspace.layout.multiStyle
        lastProfileGridAspect = workspace.layout.profileGridAspect
        // The hidden Viewer no longer reports its frame time; stepping and overlays fall back to the playhead.
        workspace.lastFrameTime = nil
        // Any edit, undo, Batch apply or style reload republishes the workspace. Fingerprints decide what changed.
        workspace.objectWillChange
            .filter { [weak self] _ in MainActor.assumeIsolated { self?.readingGrades == false } }
            .throttle(for: .milliseconds(66), scheduler: DispatchQueue.main, latest: true)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshGrades()
                    // The Viewer checks capture readiness on every redraw; the cells check on every change.
                    self?.tryCapture()
                }
            }
            .store(in: &watches)
        // The file being edited does not wait for that: its cell follows each edit at the display's rate.
        workspace.objectWillChange
            .filter { [weak self] _ in MainActor.assumeIsolated { self?.readingGrades == false } }
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.queueCurrentRefresh() } }
            .store(in: &watches)
        workspace.$selection.removeDuplicates().dropFirst()
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Wait for the change to land, then route audio to the new current file.
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.applyAudio() } }
                }
            }
            .store(in: &watches)
        // Hold-to-Compare and Section Compare apply to the current cell only (`UX-029`, `Plan 131`).
        workspace.$compareMode.removeDuplicates().dropFirst()
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let current = self.workspace.selection, let cell = self.cells[current] {
                        self.renderLatest(cell)
                    }
                    self.applyAudio()
                }
            }
            .store(in: &watches)
        workspace.$activeSectionCompare.removeDuplicates().dropFirst()
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let current = self.workspace.selection, let cell = self.cells[current] {
                        self.renderLatest(cell)
                    }
                    self.applyAudio()
                }
            }
            .store(in: &watches)
        // The clip reaching its end, or native reverse reaching its start, stops the transport without a hook.
        workspace.$playing.removeDuplicates().dropFirst().filter { !$0 }
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.transportChanged() } }
                }
            }
            .store(in: &watches)
        // Capture probes and style previews ask the Viewer to draw again; Multi answers with its cells.
        workspace.viewerRedraw
            .sink { [weak self] in MainActor.assumeIsolated { self?.tryCapture() } }
            .store(in: &watches)
    }

    /// The window the preview is in, to pause cells while it is hidden and to capture it in automation.
    func attach(window newWindow: NSWindow?) {
        guard newWindow !== window else { return }
        if let occlusionObservation { NotificationCenter.default.removeObserver(occlusionObservation) }
        occlusionObservation = nil
        stopPulling()
        window = newWindow
        guard let newWindow else { return }
        windowVisible = newWindow.occlusionState.contains(.visible)
        occlusionObservation = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: newWindow, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let window = self.window else { return }
                self.windowVisibilityChanged(window.occlusionState.contains(.visible))
            }
        }
        ensurePulling()
        tryCapture()
    }

    private func windowVisibilityChanged(_ visible: Bool) {
        guard visible != windowVisible else { return }
        windowVisible = visible
        guard isActive else { return }
        if visible {
            if workspace.layout.multiStyle == .profileGrid {
                syncProfileGridCovers()
            } else {
                transportChanged()
            }
        } else {
            // Nothing on screen: stop decoding. The transport's own player keeps playing, so cells re-sync when
            // the window shows again.
            for cell in cells.values where cell.isVideo {
                cell.player?.pause()
                cell.ownPlayback = false
                cell.playing = false
            }
        }
    }

    // MARK: Grades

    /// Refreshes the current file's cell once the change that is being published has landed.
    private func queueCurrentRefresh() {
        guard !currentRefreshQueued else { return }
        currentRefreshQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.currentRefreshQueued = false
                // A grade still being prepared picks up the newest edit when it finishes. Restarting it on every
                // step of a drag could keep it from ever finishing. A timeline edit reloads the clip, so it waits for
                // the throttled refresh.
                guard let current = self.workspace.selection, let cell = self.cells[current],
                      cell.requestedFingerprint == cell.fingerprint,
                      !cell.isVideo || cell.timeline == self.workspace.grade.timeline.withoutShotVolumes else { return }
                // The throttled refresh checks the style files on disk.
                self.refreshGrades(of: [current], checkStyleFiles: false)
            }
        }
    }

    private func refreshGrades() {
        refreshGrades(of: files, checkStyleFiles: true)
    }

    /// Recomputes each cell's committed grade and fingerprint, and prepares and renders the ones that changed.
    private func refreshGrades(of files: [URL], checkStyleFiles: Bool) {
        guard isActive, !files.isEmpty else { return }
        readingGrades = true
        let entries = workspace.unifyGrades(for: files, checkStyleFiles: checkStyleFiles)
        readingGrades = false
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for (url, entry) in zip(files, entries) {
            guard let cell = cells[url] else { continue }
            var grade = entry.grade
            var fingerprint = entry.fingerprint
            // The viewer renders the current file with the workspace's Auto result; use the same one.
            if url == workspace.selection { grade.autoAdjustment = workspace.currentAutoAdjustment }
            if let auto = grade.autoAdjustment, let data = try? encoder.encode(auto) { fingerprint += data }
            let needsTokens = grade.textOverlays.contains { TextTokens.containsTokens($0.content) }
            let tokenIndex = needsTokens ? workspace.textTokenIndex(for: url) : nil
            let savedPlaces = needsTokens ? workspace.placeNames.savedNames : nil
            if needsTokens {
                if let cachedMetadata = workspace.cachedTextTokenMetadata(for: url) {
                    let context = TextTokenContext(source: url, metadata: cachedMetadata,
                                                   savedPlaces: savedPlaces, index: tokenIndex)
                    grade.textTokenContext = context
                    if let data = try? encoder.encode(context) { fingerprint += data }
                } else {
                    if let tokenIndex { fingerprint += Data("|tokIdx:\(tokenIndex)".utf8) }
                    if let savedPlaces, let data = try? encoder.encode(savedPlaces) { fingerprint += data }
                }
            }
            guard cell.requestedFingerprint != fingerprint else { continue }
            cell.requestedFingerprint = fingerprint
            prepare(cell, grade: grade, fingerprint: fingerprint, savedPlaces: savedPlaces, tokenIndex: tokenIndex)
        }
    }

    /// Resolves defaults and Auto analysis once, as preview and export do (`GradeEngine.preparedGrade`).
    private func prepare(_ cell: MultiPreviewCellModel, grade: Grade, fingerprint: Data,
                         savedPlaces: MediaPlaces.SavedNames?, tokenIndex: Int?) {
        cell.prepareTask?.cancel()
        let url = cell.url
        if let known = preparedGrades[url], known.fingerprint == fingerprint {
            apply(known.grade, fingerprint: fingerprint, to: cell)
            return
        }
        let engine = engine
        cell.prepareTask = Task { [weak self, weak cell] in
            let request = Task.detached(priority: .userInitiated) { () async throws -> Grade in
                var ready = grade
                if ready.textTokenContext == nil,
                   ready.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
                    let metadata: MediaMetadata?
                    if let catalog = try? await MediaMetadataReader.readCatalog([url]),
                       let entry = catalog[url] {
                        metadata = entry
                    } else {
                        metadata = try? await MediaMetadataReader.read(url)
                    }
                    try Task.checkCancellation()
                    ready.textTokenContext = TextTokenContext(source: url, metadata: metadata,
                                                              savedPlaces: savedPlaces, index: tokenIndex)
                }
                return try await engine.preparedGrade(for: url, with: ready)
            }
            let prepared: Grade
            do {
                prepared = try await withTaskCancellationHandler(operation: { try await request.value },
                                                                 onCancel: { request.cancel() })
            } catch {
                guard !Task.isCancelled else { return }
                // Show the edits without Auto rather than nothing, as the viewer does while Auto fails.
                var fallback = grade
                fallback.input = grade.input.supported(for: url)
                if !GradeEngine.isVideo(url) { fallback.technicalLook = nil }
                fallback.autoAdjustment = nil
                if fallback.textTokenContext == nil,
                   fallback.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
                    fallback.textTokenContext = TextTokenContext(source: url, metadata: nil,
                                                                 savedPlaces: savedPlaces, index: tokenIndex)
                }
                prepared = fallback
            }
            guard !Task.isCancelled, let self, let cell, self.cells[url] === cell,
                  cell.requestedFingerprint == fingerprint else { return }
            self.preparedGrades[url] = (fingerprint, prepared)
            self.apply(prepared, fingerprint: fingerprint, to: cell)
            if url == self.workspace.selection { self.queueCurrentRefresh() }
        }
    }

    private func apply(_ grade: Grade, fingerprint: Data, to cell: MultiPreviewCellModel) {
        cell.grade = grade
        cell.fingerprint = fingerprint
        if cell.isVideo {
            if cell.player == nil && cell.loadTask == nil || cell.timeline != grade.timeline.withoutShotVolumes {
                loadVideo(cell)
            } else {
                if workspace.layout.multiStyle == .profileGrid, cell.appliedReelCover != grade.reelCover {
                    cell.appliedReelCover = grade.reelCover
                    let target = resolvedProfileGridTime(for: cell, grade: grade)
                    seek(cell, to: target, precise: true)
                }
                renderLatest(cell)
            }
            applyAudio()
        } else {
            let lensCorrection = grade.geometry.rawLensCorrection
            if let still = cell.still, still.lensCorrection == lensCorrection,
               (still.input == .cameraRaw) == (grade.input == .cameraRaw) {
                renderLatest(cell)
            } else {
                loadStill(cell)
            }
        }
    }

    // MARK: Stills

    /// Decodes a still as the viewer does: large photos as a reduced preview, others at their own size.
    private func loadStill(_ cell: MultiPreviewCellModel) {
        guard let grade = cell.grade else { return }
        cell.stillTask?.cancel()
        let url = cell.url
        let input = grade.input
        let lensCorrection = grade.geometry.rawLensCorrection
        let cache = workspace.rawPreviewCache
        let engine = engine
        cell.stillTask = Task { [weak self, weak cell] in
            let request = Task.detached(priority: .userInitiated) {
                try cache.openStill(.init(url, lensCorrection: lensCorrection, input: input), using: engine)
            }
            do {
                let preview = try await withTaskCancellationHandler(operation: { try await request.value },
                                                                    onCancel: { request.cancel() })
                let image = preview.image
                guard !Task.isCancelled, let self, let cell, self.cells[url] === cell else { return }
                cell.still = (image, preview.sourceScale, input, lensCorrection)
                if image.extent.height > 0 {
                    cell.contentAspect = image.extent.width / image.extent.height
                }
                self.renderLatest(cell)
            } catch {
                guard !Task.isCancelled, let cell else { return }
                cell.failure = FailureText.plainReason(for: error)
                self?.tryCapture()
            }
        }
    }

    // MARK: Video

    /// Opens the clip with its timeline edits applied, as the workspace's player does, and shows the frame at
    /// the transport's time.
    private func loadVideo(_ cell: MultiPreviewCellModel) {
        guard let grade = cell.grade else { return }
        let wasPlaying = cell.playing && !cell.ownPlayback
        cell.resetVideo()
        let url = cell.url
        let timeline = grade.timeline
        // Shot volumes update the audio tap in place, so the cell tracks only structural timeline changes.
        let loadedTimeline = timeline.withoutShotVolumes
        cell.timeline = loadedTimeline
        cell.loadTask = Task { [weak self, weak cell] in
            do {
                let prepared = try await MediaFormats.prepareVideoWithWarnings(url)
                try Task.checkCancellation()
                let asset = prepared.makeAsset(preciseTiming: timeline.hasRetimeEdits)
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    throw LuttyError.message("This file has no video track.")
                }
                async let lengthLoad = asset.load(.duration)
                let (transform, size, descriptions) = try await track.load(
                    .preferredTransform, .naturalSize, .formatDescriptions)
                let sourceLengthTime = try await lengthLoad
                let sourceLength = sourceLengthTime.seconds
                let sourceDuration = sourceLength.isFinite ? max(0, sourceLength) : 0
                let carrier: RetimedPlaybackCarrier?
                let snappedSegments: [TimelineSegment]
                let item: AVPlayerItem
                let resolvedDuration: Double
                if timeline.hasRetimeEdits {
                    let builtCarrier = try await RetimedPlaybackCarrier(original: asset, timeline: timeline)
                    try Task.checkCancellation()
                    carrier = builtCarrier
                    snappedSegments = builtCarrier.snappedSegments
                    item = AVPlayerItem(asset: builtCarrier.composition)
                    resolvedDuration = builtCarrier.duration.seconds
                } else {
                    carrier = nil
                    if !loadedTimeline.hasEdits {
                        snappedSegments = timeline.segments(sourceDuration: sourceLengthTime)
                    } else if let known = self?.workspace.knownExactSegments(for: url, timeline: timeline) {
                        snappedSegments = known
                    } else if let frames = try? await VideoFrameTimeline.load(from: url),
                       let snapped = try? await frames.snappedSegments(for: timeline) {
                        snappedSegments = snapped
                    } else {
                        try Task.checkCancellation()
                        snappedSegments = timeline.segments(sourceDuration: sourceLengthTime)
                    }
                    try Task.checkCancellation()
                    let edited = try await timeline.asset(from: asset)
                    try Task.checkCancellation()
                    let editedItem = AVPlayerItem(asset: edited)
                    editedItem.audioTimePitchAlgorithm = .spectral
                    item = editedItem
                    resolvedDuration = snappedSegments.last?.end ?? timeline.duration(sourceDuration: sourceDuration)
                }
                guard let self, let cell, self.cells[url] === cell, cell.timeline == loadedTimeline else { return }
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: GradeEngine.videoPixelSettings(for: descriptions))
                item.add(output)
                let player = AVPlayer(playerItem: item)
                player.isMuted = true
                player.actionAtItemEnd = .pause
                cell.prepared = prepared
                cell.retimedCarrier = carrier
                let frameGeometry = VideoFrameGeometry(naturalSize: size, orientation: transform)
                cell.geometry = frameGeometry
                if frameGeometry.bounds.height > 0 {
                    cell.contentAspect = frameGeometry.bounds.width / frameGeometry.bounds.height
                }
                cell.hasHDRTransfer = VideoTransfer.of(descriptions).isHDR
                cell.duration = resolvedDuration
                cell.sourceDuration = sourceDuration
                cell.segments = snappedSegments
                cell.player = player
                cell.output = output
                cell.loadTask = nil
                let token = ObjectIdentifier(player)
                cell.endObservation = NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
                ) { [weak self, weak cell] _ in
                    MainActor.assumeIsolated {
                        guard let self, let cell, cell.player.map(ObjectIdentifier.init) == token else { return }
                        self.cellStopped(cell)
                    }
                }
                if self.workspace.layout.multiStyle == .profileGrid {
                    cell.appliedReelCover = cell.grade?.reelCover
                    let coverTime = self.resolvedProfileGridTime(for: cell, grade: cell.grade ?? grade)
                    self.seek(cell, to: coverTime, precise: true)
                    self.applyAudio()
                } else {
                    // The transport may have played on while the clip loaded: start from where it is now.
                    let start = self.liveTransportTime
                    self.seek(cell, to: start, precise: true)
                    self.applyAudio()
                    if wasPlaying || self.transportPlaying { self.applyTransport(to: cell, startingAt: start) }
                }
                self.loadWaveform(cell, timeline: loadedTimeline)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError), let cell else { return }
                cell.loadTask = nil
                cell.failure = FailureText.plainReason(for: error)
                self?.tryCapture()
            }
        }
    }

    /// A compact band of the clip's audio peaks, read with the same reader as the Audio lane at a lower resolution.
    private func loadWaveform(_ cell: MultiPreviewCellModel, timeline: TimelineEdits) {
        cell.waveformTask?.cancel()
        let url = cell.url
        let playbackSource = cell.retimedCarrier?.playbackSource
        cell.waveformTask = Task { [weak cell] in
            let request = Task.detached(priority: .utility) {
                if let playbackSource {
                    return try? await AudioEditing.waveform(for: playbackSource, bins: 160)
                }
                return try? await AudioEditing.waveform(from: url, timeline: timeline, bins: 160)
            }
            let waveform = await withTaskCancellationHandler(operation: { await request.value },
                                                             onCancel: { request.cancel() })
            guard !Task.isCancelled, let cell, cell.timeline == timeline else { return }
            cell.waveform = waveform
        }
    }

    private static func retimedSeekTime(for seconds: Double, carrier: RetimedPlaybackCarrier) -> CMTime {
        let clamped = min(max(0, seconds), carrier.duration.seconds)
        let nudged = TimelineEdits.roundedTime(clamped, scale: 1_000_000_000) + CMTime(value: 1, timescale: 1_000_000_000)
        let bounded = min(max(.zero, nudged), carrier.duration)
        return carrier.steppedTime(from: bounded, by: 0) ?? bounded
    }

    private func seek(_ cell: MultiPreviewCellModel, to seconds: Double, precise: Bool) {
        guard let player = cell.player else { return }
        let target = MultiPreviewCell.time(forTransport: seconds, duration: cell.duration)
        let seekTime = cell.retimedCarrier.map { Self.retimedSeekTime(for: target, carrier: $0) }
            ?? TimelineEdits.roundedTime(target)
        cell.lastSeekTarget = seekTime.seconds
        if !cell.isMoving { cell.time = seekTime.seconds }
        guard !cell.seekInFlight else {
            cell.queuedSeek = (target, precise || cell.queuedSeek?.precise == true)
            return
        }
        cell.seekInFlight = true
        let tolerance: CMTime = (cell.retimedCarrier != nil || precise) ? .zero : CMTime(value: 1, timescale: 20)
        let token = ObjectIdentifier(player)
        player.seek(to: seekTime, toleranceBefore: tolerance,
                    toleranceAfter: tolerance) { [weak self, weak cell] _ in
            Task { @MainActor in
                guard let self, let cell, cell.player.map(ObjectIdentifier.init) == token else { return }
                cell.seekInFlight = false
                if let next = cell.queuedSeek {
                    cell.queuedSeek = nil
                    self.seek(cell, to: next.seconds, precise: next.precise)
                    return
                }
                cell.awaitingFrame = true
                cell.awaitingSince = CACurrentMediaTime()
                self.ensurePulling()
            }
        }
    }

    /// A cell stopped: take the exact paused frame, and render the last one at full quality meanwhile.
    private func settle(_ cell: MultiPreviewCellModel) {
        cell.awaitingFrame = true
        cell.awaitingSince = CACurrentMediaTime()
        if let time = cell.player?.currentTime().seconds, time.isFinite { cell.time = time }
        renderLatest(cell)
        ensurePulling()
    }

    private func cellStopped(_ cell: MultiPreviewCellModel) {
        objectWillChange.send()
        cell.playing = false
        cell.ownPlayback = false
        cell.following = false
        settle(cell)
        applyAudio()
    }

    // MARK: Frames

    private var needsPulling: Bool {
        isActive && windowVisible && cells.values.contains { cell in
            cell.isVideo && (cell.isMoving || cell.awaitingFrame || cell.following)
        }
    }

    private func ensurePulling() {
        guard needsPulling else { return }
        if let window, window.screen != nil {
            if displayLink == nil {
                let link = window.displayLink(target: DisplayLinkTarget(self), selector: #selector(DisplayLinkTarget.fired(_:)))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 60)
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
            displayLink?.isPaused = false
            return
        }
        guard pullTask == nil else { return }
        pullTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.needsPulling {
                self.pullFrames(for: CACurrentMediaTime())
                try? await Task.sleep(for: Self.pullInterval)
            }
            if !Task.isCancelled { self?.pullTask = nil }
        }
    }

    private func stopPulling() {
        pullTask?.cancel()
        pullTask = nil
        displayLink?.invalidate()
        displayLink = nil
    }

    /// The display link keeps its target alive, so it must not hold the model itself.
    private final class DisplayLinkTarget: NSObject {
        private weak var model: MultiPreviewModel?

        init(_ model: MultiPreviewModel) { self.model = model }

        @MainActor @objc func fired(_ link: CADisplayLink) {
            guard let model else {
                link.invalidate()
                return
            }
            guard model.needsPulling else {
                link.isPaused = true
                return
            }
            // Pull the picture for the moment it reaches the screen, as the viewer does.
            model.pullFrames(for: link.targetTimestamp)
        }
    }

    /// Takes each moving or settling cell's newest decoded frame for `hostTime`, and moves following cells to the
    /// transport.
    private func pullFrames(for hostTime: CFTimeInterval) {
        let now = CACurrentMediaTime()
        for url in files {
            guard let cell = cells[url], cell.isVideo, let player = cell.player, let output = cell.output else { continue }
            if cell.following, !cell.seekInFlight {
                let target = MultiPreviewCell.time(forTransport: workspace.playhead, duration: cell.duration)
                if abs(target - (cell.lastSeekTarget ?? -1)) > 1 / 60 { seek(cell, to: target, precise: false) }
            }
            let moving = cell.isMoving
            guard moving || cell.awaitingFrame else { continue }
            let mapped = output.itemTime(forHostTime: hostTime)
            let playerTime = moving && mapped.isNumeric ? mapped : player.currentTime()
            guard playerTime.isNumeric else { continue }
            let seekPending = cell.seekInFlight || cell.queuedSeek != nil
            let retimedTick = cell.retimedCarrier?.steppedTime(from: playerTime, by: 0)
            let itemTime = retimedTick ?? playerTime
            let seconds = itemTime.seconds
            if moving, abs(seconds - cell.time) >= 0.1 { cell.time = seconds }
            let gap = cell.retimedCarrier?.isPictureGap(at: itemTime)
                ?? (TimelineSegment.containing(itemTime, in: cell.segments)?.isGap == true)
            var displayTime = CMTime.invalid
            if gap {
                if !cell.inGap || cell.awaitingFrame {
                    cell.inGap = true
                    cell.lastPixels = nil
                    cell.frameTime = seconds
                    cell.frameCMTime = nil
                    cell.awaitingFrame = false
                    renderLatest(cell, highQuality: !moving && !cell.following)
                }
            } else if output.hasNewPixelBuffer(forItemTime: itemTime),
                      let pixels = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &displayTime) {
                cell.inGap = false
                cell.lastPixels = pixels
                let resolvedTime: CMTime
                if let retimedTick, !seekPending {
                    resolvedTime = retimedTick
                } else if displayTime.isNumeric {
                    resolvedTime = displayTime
                } else {
                    resolvedTime = itemTime
                }
                cell.frameCMTime = resolvedTime
                cell.frameTime = resolvedTime.seconds
                cell.awaitingFrame = false
                renderLatest(cell, highQuality: !moving && !cell.following)
            } else if !cell.inGap, let retimedTick, !seekPending, cell.lastPixels != nil,
                      moving || cell.frameCMTime == retimedTick || isSameFreezeSegment(cell.frameCMTime, retimedTick, in: cell.segments) {
                if cell.frameCMTime != retimedTick {
                    cell.frameCMTime = retimedTick
                    cell.frameTime = retimedTick.seconds
                    renderLatest(cell, highQuality: !moving && !cell.following)
                }
                cell.awaitingFrame = false
            } else if cell.awaitingFrame, now - cell.awaitingSince > 2 {
                cell.awaitingFrame = false
                tryCapture()
            }
            if !moving, !cell.awaitingFrame {
                cell.time = cell.frameTime ?? seconds
                // The current file's cell shows its paused frame, which the transport steps and captures from.
                if url == workspace.selection, !workspace.playing, workspace.layout.multiStyle != .profileGrid {
                    workspace.recordMultiDisplayedFrame(
                        for: url,
                        time: cell.inGap ? nil : cell.frameCMTime,
                        inGap: cell.inGap
                    )
                }
            }
        }
    }

    private func isSameFreezeSegment(_ lhs: CMTime?, _ rhs: CMTime, in segments: [TimelineSegment]) -> Bool {
        guard let lhs,
              let lhsSegment = TimelineSegment.containing(lhs, in: segments),
              let rhsSegment = TimelineSegment.containing(rhs, in: segments) else {
            return false
        }
        return lhsSegment.isFreeze && lhsSegment.id == rhsSegment.id
    }

    /// Renders the cell's latest source with its grade at the cell's size.
    private func renderLatest(_ cell: MultiPreviewCellModel, highQuality requested: Bool? = nil) {
        guard isActive, let grade = cell.grade, let fingerprint = cell.fingerprint,
              cell.renderSize.width >= 1, cell.renderSize.height >= 1 else { return }
        let viewing = ViewingTransform.viewerSetting()
        let isProfileGrid = workspace.layout.multiStyle == .profileGrid
        let gridAspect: ProfileGridAspect? = isProfileGrid ? workspace.layout.profileGridAspect : nil
        let gridOffset: Double = (isProfileGrid && cell.isVideo) ? (grade.reelCover?.gridOffset ?? 0) : 0
        // Hold-to-Compare and Section Compare apply to the current cell only (`UX-029`, `Plan 131`).
        let isSelectedCell = cell.url == workspace.selection
        let activeCompare: String? = isSelectedCell ? workspace.compareMode : nil
        let activeSectionCompare: SectionCompareScope? = (isSelectedCell && activeCompare == nil)
            ? workspace.activeSectionCompare : nil
        var effectiveGrade = grade
        if let activeCompare {
            if activeCompare == "originalEdit", let originalGrade = workspace.originalEditCompareGrade() {
                effectiveGrade = originalGrade
            } else {
                applyingGlobalCompare(mode: activeCompare, to: &effectiveGrade)
            }
        } else if let activeSectionCompare {
            applyingSectionCompare(activeSectionCompare, to: &effectiveGrade)
        }
        let request: MultiPreviewCell.Request
        var pictureOwner: UUID?
        if cell.isVideo {
            guard let geometry = cell.geometry else { return }
            let highQuality = requested ?? !cell.isMoving
            if cell.inGap {
                request = .init(source: CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: geometry.bounds.size)),
                                grade: effectiveGrade, time: cell.frameTime, size: cell.renderSize, isGap: true,
                                highQuality: highQuality, viewing: viewing,
                                profileGridAspect: gridAspect, profileGridOffset: gridOffset)
            } else {
                guard let pixels = cell.lastPixels else { return }
                if let frameCMTime = cell.frameCMTime {
                    pictureOwner = ShotFrameOwner.sectionID(at: frameCMTime, in: cell.segments, mode: .point)
                } else if let frameTime = cell.frameTime {
                    pictureOwner = ShotFrameOwner.sectionID(at: frameTime, in: cell.segments, mode: .point)
                }
                let cellGrade = effectiveGrade.resolvingShotPicture(for: pictureOwner)
                let sourceIsHDR = ViewerSurface.isHighDynamicRange(
                    sourceIsTaggedHDR: cell.hasHDRTransfer,
                    input: cellGrade.input
                ) && GradeEngine.receivesHDRInputTransform(pixels, input: cellGrade.input)
                // Clean aperture and natural size, placed exactly as export places them.
                request = .init(source: geometry.present(pixels, using: engine, input: effectiveGrade.input), grade: cellGrade,
                                time: cell.frameTime, size: cell.renderSize, highQuality: highQuality, viewing: viewing,
                                profileGridAspect: gridAspect, profileGridOffset: gridOffset,
                                sourceIsHDR: sourceIsHDR)
            }
        } else {
            guard let still = cell.still else { return }
            var stillGrade = effectiveGrade
            // Render with the input the still was developed for, as the viewer does.
            stillGrade.input = still.input
            stillGrade.technicalLook = nil
            request = .init(source: still.image, grade: stillGrade, time: nil, size: cell.renderSize,
                            sourceScale: still.scale, viewing: viewing,
                            profileGridAspect: gridAspect, profileGridOffset: 0)
        }
        var key: MultiPreviewFrameKey?
        if request.highQuality, activeCompare != "originalEdit" {
            var stamp = fingerprint
            stamp += Data(viewing.rawValue.utf8)
            if let activeCompare {
                stamp += Data("|compare:\(activeCompare)".utf8)
            } else if let activeSectionCompare {
                stamp += Data("|sectionCompare:\(activeSectionCompare.rawValue)".utf8)
            }
            if let gridAspect {
                stamp += Data("|grid:\(gridAspect.rawValue):\(Int((gridOffset * 1000).rounded()))".utf8)
            }
            if !grade.shotGrades.isEmpty {
                stamp += Data("|owner:\(pictureOwner?.uuidString ?? "none")".utf8)
            }
            if cell.inGap {
                stamp += Data("|gap".utf8)
            }
            if let tokenContext = grade.textTokenContext {
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                if let data = try? encoder.encode(tokenContext) {
                    stamp += data
                }
            }
            let frameKey = MultiPreviewFrameKey(file: cell.url, fingerprint: stamp,
                                                time: cell.isVideo ? (cell.frameTime ?? 0) : nil, size: cell.renderSize)
            if let cached = cache.value(for: frameKey) {
                cell.pendingRequest = nil
                cell.image = cached
                cell.failure = nil
                tryCapture()
                return
            }
            key = frameKey
        }
        cell.pendingRequest = (request, key)
        pump()
    }

    /// Starts pending renders, the current file first, up to `maxConcurrentRenders` at once.
    private func pump() {
        guard inFlight < Self.maxConcurrentRenders else { return }
        let current = workspace.selection
        let order = files.filter { $0 == current } + files.filter { $0 != current }
        for url in order {
            guard inFlight < Self.maxConcurrentRenders else { return }
            guard let cell = cells[url], !cell.rendering, let pending = cell.pendingRequest else { continue }
            cell.pendingRequest = nil
            cell.rendering = true
            inFlight += 1
            let engine = engine
            let request = pending.request
            let key = pending.key
            renderQueue.async { [weak self, weak cell] in
                let image = autoreleasepool { MultiPreviewCell.cgImage(for: request, using: engine) }
                Task { @MainActor in
                    guard let self else { return }
                    self.inFlight -= 1
                    if let cell {
                        cell.rendering = false
                        if self.cells[cell.url] === cell, let image {
                            cell.image = image
                            cell.failure = nil
                            if let key { self.cache.insert(image, for: key) }
                        }
                    }
                    self.pump()
                    self.tryCapture()
                }
            }
        }
    }

    /// Re-syncs cells when switching between Compare and Profile Grid or changing the Profile Grid aspect ratio.
    func layoutStyleChanged() {
        guard isActive else { return }
        let style = workspace.layout.multiStyle
        let aspect = workspace.layout.profileGridAspect
        let styleChanged = style != lastMultiStyle
        let aspectChanged = aspect != lastProfileGridAspect
        lastMultiStyle = style
        lastProfileGridAspect = aspect
        guard styleChanged || aspectChanged else { return }
        if style == .profileGrid {
            if styleChanged {
                syncProfileGridCovers()
            } else {
                for cell in cells.values {
                    renderLatest(cell)
                }
            }
        } else if styleChanged {
            for cell in cells.values {
                cell.appliedReelCover = nil
                renderLatest(cell)
            }
            transportChanged()
        }
    }

    /// Pauses video cells and seeks each loaded video cell to its resolved Reel Cover frame (or 0 s)
    /// when switching into Profile Grid presentation mode.
    func syncProfileGridCovers() {
        guard isActive else { return }
        for cell in cells.values {
            if cell.isVideo {
                if cell.isMoving { cell.player?.pause() }
                cell.playing = false
                cell.ownPlayback = false
                cell.following = false
                if let grade = cell.grade, cell.player != nil {
                    cell.appliedReelCover = grade.reelCover
                    let target = resolvedProfileGridTime(for: cell, grade: grade)
                    seek(cell, to: target, precise: true)
                }
            }
            renderLatest(cell)
        }
    }

    private func resolvedProfileGridTime(for cell: MultiPreviewCellModel, grade: Grade) -> Double {
        guard let cover = grade.reelCover else { return 0 }
        let sourceDur = cell.sourceDuration > 0 ? cell.sourceDuration : cell.duration
        return cover.resolvedTime(in: grade.timeline, sourceDuration: sourceDur).editedSeconds
    }

    // MARK: Transport (driven from WorkspacePlayback.swift's Multi preview hooks)

    /// True while the tray's transport plays the current clip.
    private var transportPlaying: Bool {
        workspace.isVideo && workspace.playing && !workspace.scrubbing
    }

    /// The transport's time now: the playhead while it plays, since `transportTime` changes only when the
    /// transport starts, stops or seeks; otherwise the time it last stopped or seeked to. Cells that load, or come
    /// onto the page, start here.
    private var liveTransportTime: Double {
        transportPlaying ? workspace.playhead : transportTime
    }

    /// How far a playing cell may be from the transport when it (re)starts before it is moved back in step.
    private static let restartTolerance = 0.25

    /// Play, pause, rate or scrub changed: every video cell follows the transport.
    func transportChanged() {
        guard isActive, workspace.layout.multiStyle != .profileGrid else { return }
        if workspace.isVideo {
            let current = workspace.player.currentTime().seconds
            transportTime = workspace.playing || !current.isFinite ? workspace.playhead : current
        }
        for url in files {
            guard let cell = cells[url], cell.isVideo, cell.player != nil else { continue }
            applyTransport(to: cell, startingAt: transportTime)
        }
        applyAudio()
        ensurePulling()
    }

    /// The transport moved to `seconds` of the edited timeline: every cell shows the same time from its start.
    func transportSeeked(to seconds: Double, precise: Bool) {
        guard isActive, workspace.layout.multiStyle != .profileGrid, seconds.isFinite else { return }
        transportTime = seconds
        for url in files {
            guard let cell = cells[url], cell.isVideo else { continue }
            cell.ownPlayback = false
            seek(cell, to: seconds, precise: precise)
        }
    }

    private func applyTransport(to cell: MultiPreviewCellModel, startingAt seconds: Double) {
        guard let player = cell.player, let item = player.currentItem else { return }
        let mode: MultiPreviewCell.Transport
        if cell.retimedCarrier != nil, workspace.speed < 0, transportPlaying && windowVisible {
            mode = .follow
        } else {
            mode = MultiPreviewCell.transport(playing: transportPlaying && windowVisible, rate: workspace.speed,
                                              capabilities: PlaybackTransport.Capabilities(item))
        }
        cell.following = mode == .follow
        switch mode {
        case .paused:
            let wasMoving = cell.isMoving
            cell.ownPlayback = false
            cell.playing = false
            if wasMoving { player.pause() }
            // Paused together on the transport's exact time.
            if workspace.isVideo { seek(cell, to: seconds, precise: true) } else if wasMoving { settle(cell) }
        case .native(let rate):
            cell.ownPlayback = false
            guard MultiPreviewCell.playsForward(fromTransport: seconds, duration: cell.duration) else {
                // The transport is past this clip's end: hold its last frame.
                if cell.isMoving { player.pause() }
                cell.playing = false
                seek(cell, to: seconds, precise: true)
                return
            }
            // Start from the transport's time, so every cell begins in step. A cell still moving when the transport
            // (re)starts, after a seek or a rate change, is moved back in step too.
            let target = MultiPreviewCell.time(forTransport: seconds, duration: cell.duration)
            let seekTime = cell.retimedCarrier.map { Self.retimedSeekTime(for: target, carrier: $0) }
                ?? TimelineEdits.roundedTime(target)
            let position = player.currentTime().seconds
            if !cell.isMoving || !position.isFinite || abs(position - seekTime.seconds) > Self.restartTolerance {
                cell.lastSeekTarget = seekTime.seconds
                cell.queuedSeek = nil
                player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero)
            }
            player.playImmediately(atRate: rate)
            cell.playing = true
        case .follow:
            cell.ownPlayback = false
            if cell.isMoving { player.pause() }
            cell.playing = true
        }
    }

    /// Whether the Multi preview routes audio away from the current file, which mutes the workspace's player.
    var mutesCurrentFile: Bool {
        isActive && !audio.currentIsAudible(current: workspace.selection)
    }

    // MARK: Cell controls

    /// A cell's own play button plays or pauses only that cell.
    func toggleCellPlayback(_ url: URL) {
        guard let cell = cells[url], let player = cell.player else { return }
        if cell.isMoving || cell.playing {
            player.pause()
            cellStopped(cell)
            return
        }
        cell.following = false
        if !MultiPreviewCell.playsForward(fromTransport: cell.time, duration: cell.duration) {
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            cell.time = 0
        }
        cell.ownPlayback = true
        cell.playing = true
        player.playImmediately(atRate: 1)
        applyAudio()
        ensurePulling()
    }

    /// Plays or pauses every video cell on the page on its own, for when the current file is a still and the
    /// tray has no transport.
    func togglePagePlayback() {
        objectWillChange.send()
        let videos = files.compactMap { cells[$0] }.filter { $0.isVideo && $0.player != nil }
        if videos.contains(where: { $0.playing }) {
            for cell in videos where cell.playing {
                cell.player?.pause()
                cellStopped(cell)
            }
        } else {
            for cell in videos { toggleCellPlayback(cell.url) }
        }
    }

    var pageHasVideo: Bool { files.contains { cells[$0]?.isVideo == true } }
    var pagePlaying: Bool { files.contains { cells[$0]?.playing == true } }

    /// Dragging a cell's scrub bar pauses that cell and moves only it.
    func scrubCell(_ url: URL, to fraction: Double, precise: Bool) {
        guard let cell = cells[url], let player = cell.player, cell.duration > 0 else { return }
        if cell.isMoving { player.pause() }
        cell.playing = false
        cell.ownPlayback = false
        cell.following = false
        seek(cell, to: min(1, max(0, fraction)) * cell.duration, precise: precise)
        applyAudio()
    }

    /// The speaker: a click solos the cell, an Option-click mixes it in or out.
    func speakerClicked(_ url: URL, mixing: Bool) {
        if mixing { audio.mix(url, current: workspace.selection) } else { audio.solo(url) }
        applyAudio()
    }

    private func cellShouldBeHeard(_ cell: MultiPreviewCellModel) -> Bool {
        let muted = cell.grade.map { $0.audio.muted || $0.audio.removed } ?? true
        let effectiveRate = cell.ownPlayback ? 1 : workspace.speed
        return (cell.retimedCarrier == nil || effectiveRate == 1)
            && audio.cellIsAudible(cell.url, current: workspace.selection, transportPlaysCurrent: transportPlaying,
                                   rate: effectiveRate, mutedByEdits: muted)
    }

    /// Routes audio: cells are muted unless chosen, and the current file is heard through the workspace's player
    /// while the transport plays it.
    private func applyAudio() {
        guard isActive else { return }
        let current = workspace.selection
        let audible = audio.audible(current: current)
        for cell in cells.values {
            cell.audible = audible.contains(cell.url)
            cell.audioChosen = audio.isChosen(cell.url)
            guard cell.isVideo, let player = cell.player else { continue }
            let heard = cellShouldBeHeard(cell)
            if heard {
                if cell.retimedCarrier != nil {
                    // Never unmute a retimed carrier until its replacing audio tap is attached.
                    let ready = cell.audioSession != nil && player.currentItem?.audioMix != nil
                    player.isMuted = !ready
                } else {
                    player.isMuted = false
                }
                attachAudioEdits(cell)
            } else {
                player.isMuted = true
                releaseAudioEdits(cell)
            }
        }
        workspace.updatePlayerMute()
    }

    /// A heard cell plays its file's audio edits, built as the workspace's player builds them
    /// (`Workspace.refreshAudioMix`): the same tap chain and cut fades, and the loudness analysis when Normalize
    /// Loudness is on. Changed edits update the chain in place when it can take them.
    private func attachAudioEdits(_ cell: MultiPreviewCellModel) {
        guard let grade = cell.grade, let item = cell.player?.currentItem else { return }
        var rawAudio = grade.audio
        if cell.url == workspace.selection {
            if workspace.compareMode == "originalEdit", let originalGrade = workspace.originalEditCompareGrade() {
                rawAudio = originalGrade.audio
            } else {
                applyingAudioCompare(
                    compareMode: workspace.compareMode,
                    sectionCompare: workspace.activeSectionCompare,
                    to: &rawAudio
                )
            }
        }
        let edits = rawAudio.resolvingLoudnessTarget(
            ProductionExport.defaultLoudnessTarget(forPreset: workspace.activeExportPresetID))
        let levels = ShotLevels(segments: cell.segments, timeline: grade.timeline)
        if cell.audioEdits == edits, cell.audioLevels == levels {
            if cell.retimedCarrier != nil, cell.audioSession != nil, item.audioMix != nil, cellShouldBeHeard(cell) {
                cell.player?.isMuted = false
            }
            return
        }
        cell.audioEdits = edits
        cell.audioLevels = levels
        let asset = item.asset
        let carrier = cell.retimedCarrier
        let source = carrier?.playbackSource ?? AudioEditing.PlaybackSource(asset)
        // The clip's own transitions, so this cell sounds as the viewer and the export do. A changed timeline reloads
        // the cell.
        let transitions = ResolvedTransitionSpan.resolve(
            transitions: grade.timeline.transitions, segments: cell.segments, sourceDurationSeconds: cell.sourceDuration)
        let cached = edits.normalizeLoudness
            ? cell.loudness.flatMap { $0.matches(source, edits: edits, levels: levels, transitions: transitions) ? $0 : nil } : nil
        // RNNoise and Voice Isolation set the chain's latency, so turning one on builds a new session.
        let current = cell.audioSession
        let existing = current?.update(edits: edits, levels: levels, analysis: cached) == true ? current : nil
        let needsAnalysis = edits.normalizeLoudness && !edits.silencesTrack && cached == nil
        if existing != nil {
            if carrier != nil, item.audioMix != nil, cellShouldBeHeard(cell) {
                cell.player?.isMuted = false
            }
            guard needsAnalysis else { return }
        }
        cell.audioTask?.cancel()
        cell.audioTask = Task { [weak self, weak cell, weak item] in
            guard let self, let cell, let item else { return }
            do {
                let session: AudioEditing.PlaybackSession
                if let existing {
                    session = existing
                } else {
                    var initial = edits
                    if needsAnalysis { initial.normalizeLoudness = false }
                    let built = if let carrier {
                        try await carrier.replacingAudio(edits: initial, levels: levels, analysis: cached,
                                                         startingAt: item.currentTime())
                    } else {
                        try await AudioEditing.playbackSession(for: source, edits: initial, levels: levels, analysis: cached,
                                                               transitions: transitions)
                    }
                    guard !Task.isCancelled, cell.player?.currentItem === item, cell.audioEdits == edits,
                      cell.audioLevels == levels else { return }
                    if carrier == nil || built != nil { item.audioMix = built?.mix }
                    cell.audioSession = built?.session
                    if carrier != nil {
                        // Safe to unmute once the replacing tap is installed (or when the clip has no audio tracks).
                        cell.player?.isMuted = !self.cellShouldBeHeard(cell)
                    }
                    guard let built else { return }
                    session = built.session
                }
                guard needsAnalysis else { return }
                let analysis = try await AudioEditing.measureLoudness(for: source, edits: edits, levels: levels,
                                                                      transitions: transitions)
                guard !Task.isCancelled, cell.player?.currentItem === item, cell.audioEdits == edits,
                      cell.audioLevels == levels else { return }
                cell.loudness = analysis
                if analysis == nil {
                    session.updateWithoutLoudness(edits: edits, levels: levels)
                } else {
                    session.update(edits: edits, levels: levels, analysis: analysis)
                }
            } catch {
                if !Task.isCancelled, cell.player?.currentItem === item, cell.audioEdits == edits, cell.audioLevels == levels {
                    cell.audioSession?.updateWithoutLoudness(edits: edits, levels: levels)
                }
                // Keep retimed carrier muted on failure and clear cached edits so a later toggle can retry.
                if carrier != nil, cell.player?.currentItem === item {
                    cell.player?.isMuted = true
                    if cell.audioEdits == edits { cell.audioEdits = nil }
                }
            }
        }
    }

    /// A silent cell drops its audio chain, so only heard cells run the taps' readers.
    private func releaseAudioEdits(_ cell: MultiPreviewCellModel) {
        guard cell.audioEdits != nil || cell.audioSession != nil || cell.audioTask != nil else { return }
        cell.audioTask?.cancel()
        cell.audioTask = nil
        cell.audioEdits = nil
        cell.audioLevels = .none
        cell.audioSession = nil
        cell.player?.currentItem?.audioMix = nil
    }

    // MARK: Capture

    /// In an automation capture, records the window once every cell on the page has rendered (or failed).
    private func tryCapture() {
        guard isActive, workspace.isCaptureSession, workspace.awaitingCapture, let window, inFlight == 0,
              !files.isEmpty else { return }
        var image: CGImage?
        for url in files {
            guard let cell = cells[url], cell.pendingRequest == nil, !cell.rendering else { return }
            if cell.failure == nil {
                guard let rendered = cell.image else { return }
                if cell.isVideo, cell.awaitingFrame { return }
                image = image ?? rendered
            }
        }
        // `recordCaptureWindow` needs a frame for canvas tabs; any cell's stands in for the Viewer's.
        workspace.recordCaptureWindow(window, image: image ?? cells.values.compactMap(\.image).first)
    }
}
