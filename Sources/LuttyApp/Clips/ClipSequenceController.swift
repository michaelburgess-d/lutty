import AppKit
@preconcurrency import AVFoundation
import Combine
import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore
import LuttyDesignSystem
import LuttyFoundation
import LuttyProject
import UniformTypeIdentifiers

/// Owns the open project's per-film clip sequences, review selection, live edits, posters, export planning and export.
/// Saved inside the project as `clips.json`, with its own undo stack like Collections.
@MainActor
final class ClipSequenceController: ObservableObject {
    enum Edge: Sendable { case start, end }
    enum Sheet: Identifiable, Equatable {
        case add(defaultStart: Double, defaultEnd: Double)
        case split(clipID: UUID, clipTitle: String, start: Double, end: Double, defaultTime: Double)
        var id: String { if case .split(let id, _, _, _, _) = self { "split-\(id.uuidString)" } else { "add" } }
    }
    struct ExportCompletion: Equatable {
        let folder: URL
        let saved: [PlannedClip]
        let failed: [ClipExportResult.Failure]
        let captionsOmitted: Bool
    }
    /// What Suggest Titles has to say. `needsWords` offers the way to make a transcript.
    struct TitleNotice: Equatable { let message: String; let needsWords: Bool }
    struct PosterKey: Hashable, Sendable { let path: String; let tenthSecond: Int }

    private static let posterCacheLimit = 180, maxConcurrentPosters = 4, minimumGap = 0.05
    weak var workspace: Workspace?
    private var durationObserver: AnyCancellable?

    @Published private(set) var store = ProjectClipSequences()
    private(set) var hasStoredClips = false
    @Published var isOpen = false
    @Published private(set) var filmURL: URL?
    @Published var returnFilmURL: URL?
    @Published var selectedClipID: UUID? { didSet { if oldValue != selectedClipID { scheduleCardPreview() } } }
    @Published var sheet: Sheet?
    @Published var liveSequence: ClipSequence?
    private var liveEditLabel: String?
    private var gestureCommitTask: Task<Void, Never>?

    @Published private(set) var filmDuration = 0.0
    @Published private(set) var filmFPS = 30.0
    @Published private(set) var subtitleSource: ClipSubtitleSource?
    @Published private(set) var checkingSubtitles = false
    @Published private(set) var posterRevision = 0
    private var posterCache: [PosterKey: CGImage] = [:], posterOrder: [PosterKey] = []
    private var visibleClipIDs: Set<UUID> = [], posterTasks: [UUID: Task<Void, Never>] = [:], failedPosters: Set<PosterKey> = []
    private var posterAssetTask: Task<AVURLAsset?, Never>?
    private var filmInfoTask: Task<Void, Never>?
    private var subtitleTask: Task<Void, Never>?
    private var chapterActionTask: Task<Void, Never>?

    @Published private(set) var finding = false
    @Published var findNotice: String?
    private var findTask: Task<Void, Never>?

    @Published private(set) var suggestingTitles = false
    @Published var titleNotice: TitleNotice?
    private var titlesTask: Task<Void, Never>?

    /// The selected clip's title card, as it will export in each shape.
    @Published private(set) var cardPreviews: [ClipCardPreview] = []
    @Published private(set) var loadingCardPreview = false
    @Published private(set) var cardPreviewError: String?
    private var cardPreviewClipID: UUID?
    private var cardPreviewTask: Task<Void, Never>?

    @Published var presetID: String = ExportPresetCatalog.originalID {
        didSet { if oldValue != presetID { exportError = nil; schedulePlanRefresh() } }
    }
    @Published var destinationDirectory: URL? {
        didSet { if oldValue != destinationDirectory { exportError = nil; schedulePlanRefresh() } }
    }
    @Published private(set) var plannedClips: [PlannedClip] = []
    @Published private(set) var chapterList: ClipChapterList?
    @Published private(set) var planning = false
    @Published private(set) var planError: String?
    private var planTask: Task<Void, Never>?
    private var planGeneration = 0

    @Published private(set) var exporting = false
    @Published private(set) var exportingFilmURL: URL?
    @Published private(set) var exportedCount = 0
    @Published private(set) var exportTotal = 0
    @Published private(set) var exportFraction = 0.0
    @Published var exportError: String?
    @Published var lastExportCompletion: ExportCompletion?
    private var exportTask: Task<Void, Never>?
    private var projectGeneration = 0, filmGeneration = 0

    init(workspace: Workspace) {
        self.workspace = workspace
        durationObserver = workspace.$sourceDuration.dropFirst().removeDuplicates().sink { [weak self] _ in
            MainActor.assumeIsolated { if self?.isOpen == true { self?.objectWillChange.send() } }
        }
    }

    // MARK: - Derived State

    var canonicalFilmPath: String? { filmURL.map { CanonicalPath.standardized($0.path) } }
    var activeSequence: ClipSequence {
        guard let path = canonicalFilmPath else { return ClipSequence(path: "") }
        if let liveSequence, liveSequence.path == path { return liveSequence }
        return store[path] ?? ClipSequence(path: path)
    }
    var activeClips: [SequenceClip] { activeSequence.clips }
    var selectedClip: SequenceClip? { selectedClipID.flatMap { id in activeClips.first { $0.id == id } } }
    var selectedClipIndex: Int? { selectedClipID.flatMap { id in activeClips.firstIndex { $0.id == id } } }
    var includedClips: [SequenceClip] { activeClips.filter(\.isIncluded) }
    var totalIncludedDuration: Double { includedClips.reduce(0) { $0 + max(0, $1.end - $1.start) } }
    var hasMultipleShapes: Bool { activeSequence.shapes.count > 1 }
    var plannedByClipID: [UUID: [PlannedClip]] { Dictionary(grouping: plannedClips, by: \.id) }
    var problemPlannedClips: [PlannedClip] { plannedClips.filter { $0.problem != nil } }
    var readyExportCount: Int {
        plannedClips.isEmpty
            ? includedClips.count * activeSequence.shapes.count
            : plannedClips.count { $0.problem == nil }
    }
    var isExportingActiveFilm: Bool {
        exporting && filmURL != nil && filmURL?.standardizedFileURL == exportingFilmURL?.standardizedFileURL
    }
    var canExport: Bool { !exporting && !finding && filmURL != nil && !includedClips.isEmpty && readyExportCount > 0 }
    var videoPresets: [ExportPresetDefinition] { ExportPresetCatalog.presets(for: .video).filter { $0.id != "poster-frame" } }
    var selectedPresetTitle: String { ExportPresetCatalog.definition(for: presetID)?.title ?? "Original" }
    var usedFiles: [URL] { store.files }
    var canUndo: Bool { liveSequence != nil || store.undoLabel != nil }
    var canRedo: Bool { liveSequence == nil && store.redoLabel != nil }
    var undoTitle: String? {
        if let liveEditLabel { return liveEditLabel }
        return historyMenuTitle(label: store.undoLabel, path: store.undoPath)
    }
    var redoTitle: String? {
        guard liveSequence == nil else { return nil }
        return historyMenuTitle(label: store.redoLabel, path: store.redoPath)
    }

    private func historyMenuTitle(label: String?, path: String?) -> String? {
        guard let label else { return nil }
        if let path, path != canonicalFilmPath {
            return "\(label) (\(URL(fileURLWithPath: path).lastPathComponent))"
        }
        return label
    }

    var canToggleCaptions: Bool { !checkingSubtitles && subtitleSource?.isAvailable == true }
    var effectiveCaptionsEnabled: Bool { activeSequence.captions && subtitleSource?.isAvailable == true }
    var captionsUnavailableReason: String? {
        if filmURL == nil { return "Open a video first." }
        if checkingSubtitles { return "Checking this video for subtitles…" }
        return subtitleSource?.unavailableReason
    }
    var captionsTooltipDetail: String {
        if let reason = captionsUnavailableReason { return reason }
        if let summary = subtitleSource?.summary(selectedTrack: activeSequence.captionTrack) {
            return "Write an .srt caption file beside each exported video. \(summary)."
        }
        return "Write an .srt caption file beside each exported video, cut and retimed to match each clip."
    }
    var embeddedSubtitleTracks: [FrameTrack] {
        if case .embedded(let tracks) = subtitleSource { return tracks }
        return []
    }
    var selectedCaptionTrackID: Int {
        subtitleSource?.resolvedTrack(preferred: activeSequence.captionTrack)?.id
            ?? embeddedSubtitleTracks.first?.id
            ?? 0
    }

    var chapterListUnavailableReason: String? {
        if filmURL == nil { return "Open a video first." }
        if includedClips.isEmpty { return "Tick at least one clip to build a chapter list." }
        if !planning, let list = chapterList, list.chapters.isEmpty {
            return "No included clips appear in the edited film."
        }
        return nil
    }

    var suggestTitlesUnavailableReason: String? {
        if filmURL == nil { return "Open a video first." }
        if finding { return "Wait for Find Clips to finish." }
        if activeClips.isEmpty { return "Find or add clips first." }
        if !activeClips.contains(where: \.hasAutomaticTitle) { return "Every clip already has a title you typed." }
        return nil
    }

    var resolvedExportDirectory: URL? {
        if let destinationDirectory { return destinationDirectory }
        guard let workspace, let filmURL else { return nil }
        let root = workspace.mainExportDestination ?? workspace.defaultExportDirectory(for: filmURL, batch: false)
        let stem = filmURL.deletingPathExtension().lastPathComponent
        let cleaned = "\(stem) Clips".replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return root.appending(path: cleaned.isEmpty ? "Clips" : cleaned, directoryHint: .isDirectory)
    }

    var primaryExportTitle: String {
        let ready = readyExportCount
        guard !includedClips.isEmpty, ready > 0 else { return "Export Clips" }
        let useFiles = hasMultipleShapes || ready != includedClips.count
        if !problemPlannedClips.isEmpty {
            if useFiles { return ready == 1 ? "Export 1 Ready File" : "Export \(ready) Ready Files" }
            return ready == 1 ? "Export 1 Ready Clip" : "Export \(ready) Ready Clips"
        }
        if useFiles { return ready == 1 ? "Export 1 File" : "Export \(ready) Files" }
        return ready == 1 ? "Export 1 Clip" : "Export \(ready) Clips"
    }

    var exportConsequence: String {
        var parts = [selectedPresetTitle]
        let shapes = activeSequence.shapes
        if shapes.count > 1 || shapes != [.original] {
            parts.append(shapes.map(\.title).joined(separator: ", "))
        }
        if effectiveCaptionsEnabled {
            parts.append(".srt")
        }
        if activeSequence.titleCard {
            parts.append("Title Card")
        }
        if let folder = resolvedExportDirectory {
            parts.append(folder.standardizedFileURL.pathComponents.filter { $0 != "/" }.suffix(2).joined(separator: "/"))
        }
        return parts.joined(separator: " · ")
    }

    var sidecarForSave: ProjectClipSequences? {
        guard hasStoredClips || !store.files.isEmpty || liveSequence != nil else { return nil }
        guard let liveSequence, let liveEditLabel else { return store }
        var saved = store; Self.writeSequence(liveSequence, label: liveEditLabel, into: &saved); return saved
    }

    // MARK: - Project Lifecycle

    func loadFromProject(_ saved: ProjectClipSequences?, viewState: ProjectViewState,
                         projectKind: ProjectKind, relinks: ProjectPathRemap = ProjectPathRemap()) {
        resetForProjectSwitch()
        store = saved ?? ProjectClipSequences(); hasStoredClips = saved != nil
        if case .string(let rawPath) = viewState.unknownFields["clipsFilmPath"], !rawPath.isEmpty {
            filmURL = URL(fileURLWithPath: relinks.newPath(for: rawPath) ?? rawPath).standardizedFileURL
        }
        if case .string(let rawPreset) = viewState.unknownFields["clipsPresetID"],
           ExportPresetCatalog.definition(for: rawPreset)?.supports(isVideo: true) == true { presetID = rawPreset }
        let savedOpen: Bool = if case .bool(let flag) = viewState.unknownFields["clipsOpen"] { flag } else { false }
        isOpen = projectKind.supportsClipSequences && viewState.lastPage == Page.media.automationName && savedOpen && filmURL != nil
        syncSelection()
        if isOpen { loadFilmInfo(); loadSubtitleInfo(); schedulePlanRefresh() }
    }

    func persistViewState(into viewState: inout ProjectViewState) {
        viewState.unknownFields["clipsOpen"] = isOpen && canonicalFilmPath != nil ? .bool(true) : nil
        viewState.unknownFields["clipsFilmPath"] = canonicalFilmPath.map { .string($0) }
        viewState.unknownFields["clipsPresetID"] = presetID != ExportPresetCatalog.originalID ? .string(presetID) : nil
    }

    func resetForProjectSwitch() {
        cancelAllTasks(); discardLiveGesture()
        store = ProjectClipSequences(); hasStoredClips = false; isOpen = false
        filmURL = nil; returnFilmURL = nil; destinationDirectory = nil
        presetID = ExportPresetCatalog.originalID; visibleClipIDs = []; resetFilmState()
    }

    func relink(_ moves: ProjectPathRemap) {
        commitPendingGesture()
        var changed = false
        if let updated = try? moves.updated(store) { store = updated; hasStoredClips = true; changed = true }
        if let current = filmURL {
            let remapped = moves.newURL(for: current).standardizedFileURL
            if remapped != current { filmURL = remapped; changed = true }
        }
        if let ret = returnFilmURL { returnFilmURL = moves.newURL(for: ret).standardizedFileURL }
        if let exportingURL = exportingFilmURL { exportingFilmURL = moves.newURL(for: exportingURL).standardizedFileURL }
        guard changed else { return }
        cancelSuggestTitles(); filmGeneration += 1; clearPosters()
        if isOpen { loadFilmInfo(); loadSubtitleInfo(); scheduleVisiblePosters(); schedulePlanRefresh() }
        workspace?.scheduleProjectSidecarSave()
    }

    func purgeRemovedMedia(_ files: Set<URL>) {
        guard !files.isEmpty else { return }
        let removedPaths = Set(files.map { CanonicalPath.standardized($0.path) })
        if let pending = liveSequence, removedPaths.contains(pending.path) {
            discardLiveGesture()
        }
        let storeChanged = store.purge(paths: removedPaths)
        if let current = filmURL, removedPaths.contains(CanonicalPath.standardized(current.path)) {
            cancelFilmScopedTasks()
            filmGeneration += 1
            filmURL = nil
            resetFilmState()
            isOpen = false
        }
        if let ret = returnFilmURL, removedPaths.contains(CanonicalPath.standardized(ret.path)) {
            returnFilmURL = nil
        }
        if storeChanged {
            hasStoredClips = true
            workspace?.scheduleProjectSidecarSave()
        }
    }

    func fileEditsChanged() { if isOpen { schedulePlanRefresh() } }

    // MARK: - Navigation & Mode

    func open(film rawURL: URL) {
        guard let workspace, workspace.supportsClips else { return }
        // Clips belong to the real file, as in a Reel, so a virtual copy opens its original.
        let url = rawURL.mediaFile.standardizedFileURL
        guard GradeEngine.isVideo(url) else { workspace.reportWorkflowStatus("Select a video to make a clip sequence."); return }
        if workspace.collectionsLoaded { workspace.collections.close() }
        if workspace.frameFinderOpen { workspace.closeFrameFinder() }
        if workspace.cull.isCullMode { workspace.setCullMode(false) }
        if workspace.playing { workspace.stopTransport() }
        if workspace.previewFullscreen { workspace.leavePreviewFullscreen() }
        if workspace.selection != url { workspace.select(url) }
        if filmURL != url { commitPendingGesture(); cancelFilmScopedTasks(); filmGeneration += 1; filmURL = url; resetFilmState() }
        returnFilmURL = nil
        if workspace.page != .media { workspace.page = .media }
        if !isOpen { isOpen = true; workspace.scheduleProjectSidecarSave(marksChange: false) }
        syncSelection(); loadFilmInfo(); loadSubtitleInfo(); scheduleVisiblePosters(); schedulePlanRefresh()
    }

    func close() {
        commitPendingGesture(); guard isOpen else { return }
        isOpen = false; sheet = nil; cancelFind(); cancelSuggestTitles(); cancelPosters(); cancelPlan()
        chapterActionTask?.cancel(); chapterActionTask = nil
        workspace?.scheduleProjectSidecarSave(marksChange: false)
    }

    func returnFromMedia() { guard let target = returnFilmURL ?? filmURL else { return }; returnFilmURL = nil; open(film: target) }
    func pageAppeared() { loadFilmInfo(); loadSubtitleInfo(); scheduleVisiblePosters(); schedulePlanRefresh() }
    func pageDisappeared() { commitPendingGesture(); cancelPosters(); cancelPlan() }

    // MARK: - Undo / Redo & Live Gestures

    @discardableResult func undo() -> String? { applyHistory(isUndo: true) }
    @discardableResult func redo() -> String? { applyHistory(isUndo: false) }

    private func applyHistory(isUndo: Bool) -> String? {
        commitPendingGesture()
        cancelFind(); cancelSuggestTitles()
        if let workspace {
            let present = Set(workspace.media.map { CanonicalPath.standardized($0.path) })
            while let nextPath = isUndo ? store.undoPath : store.redoPath, !present.contains(nextPath) {
                store.purge(paths: [nextPath])
            }
        }
        guard let step = isUndo ? store.undoStep() : store.redoStep() else { return nil }
        hasStoredClips = true
        let switchedFilm = step.path != canonicalFilmPath
        if switchedFilm {
            let targetURL = URL(fileURLWithPath: step.path).standardizedFileURL
            cancelFilmScopedTasks()
            filmGeneration += 1
            filmURL = targetURL
            resetFilmState()
            if let workspace, workspace.media.contains(where: { $0.standardizedFileURL == targetURL }) {
                if workspace.selection != targetURL { workspace.select(targetURL) }
            }
            loadFilmInfo()
            loadSubtitleInfo()
        }
        afterStoreMutation()
        if switchedFilm {
            return "\(step.label) (\(URL(fileURLWithPath: step.path).lastPathComponent))"
        }
        return step.label
    }

    func commitPendingGesture() {
        gestureCommitTask?.cancel(); gestureCommitTask = nil
        guard let pending = liveSequence, let label = liveEditLabel else { return }
        liveSequence = nil; liveEditLabel = nil
        let existing = store[pending.path]
        if existing == pending || (existing == nil && pending == ClipSequence(path: pending.path)) { return }
        Self.writeSequence(pending, label: label, into: &store)
        hasStoredClips = true; workspace?.scheduleProjectSidecarSave(); schedulePlanRefresh()
    }

    func discardLiveGesture() { gestureCommitTask?.cancel(); gestureCommitTask = nil; liveSequence = nil; liveEditLabel = nil }

    private static func writeSequence(_ sequence: ClipSequence, label: String, into store: inout ProjectClipSequences) {
        if store[sequence.path] != nil { try? store.edit(sequence.path, label) { $0 = sequence } }
        else { store.set(sequence, label) }
    }

    private func applyLiveEdit(label: String, commitImmediately: Bool = false, coalesce: Bool = false,
                               refreshesPosters: Bool = false, refreshesPlan: Bool = true,
                               cancelsFind: Bool = false,
                               _ change: (inout ClipSequence) throws -> Void) {
        if cancelsFind { cancelFind(); cancelSuggestTitles() }
        if let liveEditLabel, liveEditLabel != label { commitPendingGesture() }
        var working = activeSequence; guard !working.path.isEmpty else { return }
        let before = working
        do { try change(&working) } catch { workspace?.reportWorkflowStatus(FailureText.plainReason(for: error)); return }
        guard working != before else { if commitImmediately { commitPendingGesture() }; return }
        let committed = store[working.path] ?? ClipSequence(path: working.path)
        if working == committed {
            discardLiveGesture()
            if refreshesPosters { scheduleVisiblePosters() }
            if refreshesPlan { schedulePlanRefresh() }
            return
        }
        liveSequence = working; liveEditLabel = label
        if commitImmediately { commitPendingGesture(); return }
        if coalesce {
            workspace?.projectSession.markUserMutation()
            gestureCommitTask?.cancel()
            gestureCommitTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled { self?.commitPendingGesture() }
            }
        } else { workspace?.scheduleProjectSidecarSave() }
        if refreshesPosters { scheduleVisiblePosters() }
        if refreshesPlan { schedulePlanRefresh() }
    }

    private func editSequenceThrowing(_ label: String, cancelsFind: Bool = false,
                                      _ change: (inout ClipSequence) throws -> Void) throws {
        guard let path = canonicalFilmPath else { throw LuttyError.message("Open a video first.") }
        if cancelsFind { cancelFind(); cancelSuggestTitles() }
        commitPendingGesture()
        if store[path] != nil { try store.edit(path, label, change) }
        else { var seq = ClipSequence(path: path); try change(&seq); store.set(seq, label) }
        hasStoredClips = true; afterStoreMutation()
    }

    @discardableResult
    private func editSequence(_ label: String, cancelsFind: Bool = false,
                              _ change: (inout ClipSequence) throws -> Void) -> Bool {
        do {
            try editSequenceThrowing(label, cancelsFind: cancelsFind, change)
            return true
        } catch {
            let reason = FailureText.plainReason(for: error)
            workspace?.reportWorkflowStatus(reason)
            luttyAnnounce(reason)
            return false
        }
    }

    private func afterStoreMutation() { syncSelection(); scheduleVisiblePosters(); schedulePlanRefresh(); workspace?.scheduleProjectSidecarSave() }
    private func syncSelection() { if let id = selectedClipID, activeClips.contains(where: { $0.id == id }) { return }; selectedClipID = activeClips.first?.id }

    // MARK: - Setup, Export Options & Find Clips

    func setSplit(_ split: ClipSplit) { if activeSequence.split != split { editSequence("Change Split Method") { $0.split = split } } }
    func updateRules(label: String, live: Bool, _ change: (inout ClipRules) -> Void) {
        applyLiveEdit(label: label, commitImmediately: !live, refreshesPlan: false) { change(&$0.rules) }
    }
    func typeNamePattern(_ pattern: String) {
        if activeSequence.namePattern != pattern { applyLiveEdit(label: "Change Name Pattern") { $0.namePattern = pattern } }
    }

    func toggleShape(_ shape: ClipShape) {
        var shapes = activeSequence.shapes
        if shapes.contains(shape) {
            guard shapes.count > 1 else {
                luttyAnnounce("Keep at least one shape selected.", group: "clips.shapes")
                return
            }
            shapes.removeAll { $0 == shape }
            editSequence("Change Export Shapes") { $0.shapes = shapes }
            luttyAnnounce("Removed \(shape.title)", group: "clips.shapes")
        } else {
            let selected = Set(shapes).union([shape])
            let ordered = ClipShape.allCases.filter { selected.contains($0) }
            editSequence("Change Export Shapes") { $0.shapes = ordered }
            luttyAnnounce("Added \(shape.title)", group: "clips.shapes")
        }
    }

    func setCaptions(_ enabled: Bool) {
        if enabled, !canToggleCaptions { return }
        guard activeSequence.captions != enabled else { return }
        editSequence(enabled ? "Include Captions" : "Exclude Captions") { $0.captions = enabled }
    }

    func setCaptionTrack(_ trackID: Int) {
        guard activeSequence.captionTrack != trackID else { return }
        editSequence("Change Subtitle Track") { $0.captionTrack = trackID }
    }

    func setTitleCard(_ enabled: Bool) {
        guard activeSequence.titleCard != enabled else { return }
        editSequence(enabled ? "Turn On Title Card" : "Turn Off Title Card") { $0.titleCard = enabled }
    }

    func setTitleStyle(_ style: TextPreset) {
        guard activeSequence.titleStyle != style else { return }
        editSequence("Change Title Card Style") { $0.titleStyle = style }
    }

    /// Titles every clip that has no typed title from what is said in it, as one undo step.
    func suggestTitles() {
        commitPendingGesture()
        guard let filmURL, !suggestingTitles, suggestTitlesUnavailableReason == nil else { return }
        titleNotice = nil; suggestingTitles = true
        let sequence = activeSequence, grade = preparedGrade(for: filmURL)
        let project = projectGeneration, filmGen = filmGeneration
        titlesTask = Task { [weak self] in
            do {
                let found = try await ClipTitles.suggest(for: sequence, grade: grade)
                guard !Task.isCancelled, let self, self.isOpen,
                      self.projectGeneration == project, self.filmGeneration == filmGen else { return }
                self.titlesTask = nil; self.suggestingTitles = false
                self.workspace?.succeeded(doing: "suggest titles")
                self.applyTitles(found)
            } catch {
                guard !Task.isCancelled, let self, self.isOpen,
                      self.projectGeneration == project, self.filmGeneration == filmGen else { return }
                self.titlesTask = nil; self.suggestingTitles = false
                guard !FailureText.isCancellation(error) else { return }
                self.workspace?.report(error, doing: "suggest titles", unaffected: "Your clip titles are unchanged.")
            }
        }
    }

    private func applyTitles(_ found: ClipTitleSuggestions) {
        guard let source = found.source else {
            let message = "\(ClipTitles.noWordsReason) Click Transcribe in Text to make a transcript, then come back."
            titleNotice = TitleNotice(message: message, needsWords: true)
            luttyAnnounce(message)
            return
        }
        commitPendingGesture()
        let before = activeClips
        if !found.titles.isEmpty { editSequence("Suggest Titles") { $0.applySuggestedTitles(found.titles) } }
        let changed = zip(before, activeClips).filter { $0.0.title != $0.1.title }.count
        let silent = found.silentClips.count
        var message = changed == 0 ? "No titles changed."
            : "Gave \(changed) \(changed == 1 ? "clip" : "clips") a title from the \(source.rawValue)."
        if silent > 0 { message += " Nothing is said in \(silent) \(silent == 1 ? "clip" : "clips")." }
        if changed == 0 || silent > 0 { titleNotice = TitleNotice(message: message, needsWords: false) }
        workspace?.reportWorkflowStatus(message)
    }

    func cancelSuggestTitles() { titlesTask?.cancel(); titlesTask = nil; suggestingTitles = false }

    /// Opens the Transcript section on this film. Transcribing is left to the person.
    func openTranscript() {
        guard let workspace, let filmURL else { return }
        if workspace.selection != filmURL { workspace.select(filmURL) }
        titleNotice = nil; returnFilmURL = filmURL; close()
        workspace.openInspectorSection("text.transcript")
    }

    func findClips() {
        guard let workspace, let filmURL, let path = canonicalFilmPath, !finding else { return }
        commitPendingGesture(); cancelSuggestTitles(); findTask?.cancel(); finding = true; findNotice = nil; titleNotice = nil
        let current = activeSequence, storedMoments = workspace.clipMoments(for: filmURL)
        let moments: ClipMoments? = storedMoments.moments.isEmpty ? nil : storedMoments
        let project = projectGeneration, filmGen = filmGeneration
        let jobID = workspace.jobs.start("Find Clips in \(filmURL.lastPathComponent)", kind: .analysis,
                                         detail: current.split.displayTitle, scope: filmURL.lastPathComponent,
                                         cancellation: { [weak self] in self?.cancelFind() })
        findTask = Task { [weak self] in
            do {
                let found = try await ClipFinder.find(in: filmURL, split: current.split, moments: moments, rules: current.rules)
                guard !Task.isCancelled, let self, self.isOpen,
                      self.projectGeneration == project, self.filmGeneration == filmGen,
                      workspace.media.contains(where: { $0.standardizedFileURL == filmURL }) else {
                    workspace.jobs.finish(jobID, state: .cancelled, detail: "Cancelled"); return
                }
                self.finding = false; self.findTask = nil
                self.commitPendingGesture()
                let latest = self.activeSequence
                let next = ClipSequence(
                    path: path,
                    split: current.split,
                    rules: current.rules,
                    namePattern: latest.namePattern,
                    shapes: latest.shapes,
                    captions: latest.captions,
                    captionTrack: latest.captionTrack,
                    titleCard: latest.titleCard,
                    titleStyle: latest.titleStyle,
                    clips: found
                )
                self.store.set(next, "Find Clips"); self.hasStoredClips = true
                self.selectedClipID = found.first?.id; self.afterStoreMutation()
                workspace.succeeded(doing: "find clips")
                let noun = found.count == 1 ? "clip" : "clips"
                workspace.jobs.finish(jobID, state: .completed, detail: "Found \(found.count) \(noun)",
                                      attachment: ActivityAttachment(resultCount: found.count))
                if found.isEmpty {
                    let msg: String = switch current.split {
                    case .moments: "No clips were found from Moments. Run Find Moments on this video first, or try Silence."
                    case .silence: "No clips were found with these silence rules. Try lowering Shortest clip."
                    case .manual: "No clips yet. Use Add Clip to add ranges by hand."
                    }
                    self.findNotice = msg; luttyAnnounce(msg)
                } else { luttyAnnounce("Found \(found.count) \(noun)") }
            } catch {
                guard let self, self.isOpen,
                      self.projectGeneration == project, self.filmGeneration == filmGen else {
                    workspace.jobs.finish(jobID, state: .cancelled, detail: "Cancelled")
                    return
                }
                self.finding = false; self.findTask = nil
                if FailureText.isCancellation(error) || Task.isCancelled {
                    workspace.jobs.finish(jobID, state: .cancelled, detail: "Cancelled")
                } else {
                    workspace.report(error, doing: "find clips", unaffected: "Your existing clip list is unchanged.", job: jobID)
                }
            }
        }
    }

    func cancelFind() { findTask?.cancel(); findTask = nil; finding = false }

    // MARK: - Clip Editing

    func select(_ id: UUID?) { if selectedClipID != id { commitPendingGesture(); selectedClipID = id } }
    func selectAdjacent(delta: Int) {
        let clips = activeClips; guard !clips.isEmpty else { return }
        select(clips[selectedClipIndex.map { min(clips.count - 1, max(0, $0 + delta)) } ?? (delta < 0 ? clips.count - 1 : 0)].id)
    }
    func toggleIncluded(_ id: UUID) {
        guard let clip = activeClips.first(where: { $0.id == id }) else { return }
        let next = !clip.isIncluded, duration = max(filmDuration, clip.end)
        editSequence(next ? "Include Clip" : "Leave Out Clip", cancelsFind: true) {
            try $0.update(id, duration: duration) { $0.isIncluded = next }
        }
    }
    func typeTitle(_ title: String, for id: UUID) {
        guard let clip = activeClips.first(where: { $0.id == id }), clip.title != title else { return }
        applyLiveEdit(label: "Rename Clip", cancelsFind: true) {
            try $0.update(id, duration: max(filmDuration, clip.end)) { $0.title = title; $0.suggestedTitle = nil }
        }
    }

    func nudge(_ id: UUID, edge: Edge, by delta: Double) {
        guard let clip = activeClips.first(where: { $0.id == id }) else { return }
        let duration = max(filmDuration, clip.end)
        let target = edge == .start
            ? min(max(0, clip.start + delta), max(0, clip.end - Self.minimumGap))
            : max(clip.start + Self.minimumGap, min(duration, clip.end + delta))
        guard abs(target - (edge == .start ? clip.start : clip.end)) > 1e-6 else { return }
        applyLiveEdit(label: edge == .start ? "Nudge Clip Start" : "Nudge Clip End", coalesce: true,
                      refreshesPosters: true, cancelsFind: true) {
            try $0.update(id, duration: duration) { if edge == .start { $0.start = target } else { $0.end = target } }
        }
        luttyAnnounce("\(edge == .start ? "Start" : "End") \(FrameSearch.timecode(target))", group: "clips.nudge")
    }

    func moveClip(_ id: UUID, toIndex destination: Int, coalesce: Bool = false) {
        let clips = activeClips; guard let current = clips.firstIndex(where: { $0.id == id }) else { return }
        let bounded = min(max(0, destination), max(0, clips.count - 1)); guard bounded != current else { return }
        if coalesce { applyLiveEdit(label: "Reorder Clips", coalesce: true, cancelsFind: true) { try $0.move([id], to: bounded) } }
        else { editSequence("Reorder Clips", cancelsFind: true) { try $0.move([id], to: bounded) } }
        if let pos = activeClips.firstIndex(where: { $0.id == id }) {
            luttyAnnounce("Moved to \(pos + 1) of \(activeClips.count)", group: "clips.reorder")
        }
    }

    func reorderSelected(by delta: Int) { if let id = selectedClipID, let i = selectedClipIndex { moveClip(id, toIndex: i + delta, coalesce: true) } }

    func promptAddClip() {
        commitPendingGesture()
        let duration = max(1.0, filmDuration), lastEnd = activeClips.map(\.end).max() ?? 0
        let start = lastEnd < duration - 0.5 ? lastEnd : 0
        let end = min(duration, start + min(10.0, max(1.0, duration - start)))
        sheet = .add(defaultStart: start, defaultEnd: max(start + Self.minimumGap, end))
    }

    func promptSplitClip(_ id: UUID? = nil) {
        guard let targetID = id ?? selectedClipID, let clip = activeClips.first(where: { $0.id == targetID }) else { return }
        commitPendingGesture()
        sheet = .split(clipID: clip.id, clipTitle: activeSequence.displayTitle(clip),
                       start: clip.start, end: clip.end, defaultTime: (clip.start + clip.end) / 2)
    }

    func addClip(start: Double, end: Double, title: String) -> String? {
        let clip = SequenceClip(start: start, end: end, title: title.trimmingCharacters(in: .whitespacesAndNewlines))
        let knownDuration = filmDuration > 0 ? filmDuration : (workspace?.sourceDuration ?? 0)
        do {
            try editSequenceThrowing("Add Clip", cancelsFind: true) { try $0.add(clip, duration: knownDuration) }
            selectedClipID = clip.id; sheet = nil; luttyAnnounce("Added \(activeSequence.displayTitle(clip))"); return nil
        } catch { return FailureText.plainReason(for: error) }
    }

    func splitClip(_ id: UUID, at seconds: Double) -> String? {
        do {
            try editSequenceThrowing("Split Clip", cancelsFind: true) { try $0.split(id, at: seconds) }
            sheet = nil; luttyAnnounce("Split clip at \(FrameSearch.timecode(seconds))"); return nil
        } catch { return FailureText.plainReason(for: error) }
    }

    func canMergeWithNext(_ id: UUID) -> Bool { activeClips.firstIndex(where: { $0.id == id }).map { $0 + 1 < activeClips.count } ?? false }
    func mergeWithNext(_ id: UUID) {
        guard canMergeWithNext(id) else { return }
        if editSequence("Merge Clips", cancelsFind: true) { try $0.mergeWithNext(id) } {
            luttyAnnounce("Merged with next clip")
        }
    }

    func remove(_ id: UUID) {
        let clips = activeClips; guard let index = clips.firstIndex(where: { $0.id == id }) else { return }
        let remaining = clips.filter { $0.id != id }
        if editSequence("Remove Clip", cancelsFind: true) { try $0.remove([id]) } {
            selectedClipID = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
            luttyAnnounce("Removed clip")
        }
    }

    // MARK: - Chapter List

    func copyChapterList() {
        resolveChapterListForAction { [weak self] list in
            guard let self else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(list.text, forType: .string)
            let count = list.chapters.count
            let noun = count == 1 ? "chapter" : "chapters"
            let status = "Copied \(count) \(noun) to the clipboard."
            self.workspace?.reportWorkflowStatus(status)
            luttyAnnounce(status)
        }
    }

    func saveChapterList() {
        resolveChapterListForAction { [weak self] list in
            guard let self, let filmURL = self.filmURL else { return }
            let stem = filmURL.deletingPathExtension().lastPathComponent
            let defaultDir = self.resolvedExportDirectory?.deletingLastPathComponent() ?? filmURL.deletingLastPathComponent()
            guard let destination = FileDialogService.chooseSaveURL(
                title: "Save Chapter List",
                message: "Save a plain text chapter list for the full edited film.",
                prompt: "Save",
                defaultFileName: "\(stem) Chapters.txt",
                allowedContentTypes: [.plainText],
                directoryURL: defaultDir
            ) else { return }
            do {
                try ClipChapters.write(list, to: destination, overwrite: true)
                self.workspace?.succeeded(doing: "save the chapter list")
                let status = "Saved chapter list to \(destination.lastPathComponent)."
                self.workspace?.reportWorkflowStatus(status)
                luttyAnnounce(status)
            } catch {
                self.workspace?.report(error, doing: "save the chapter list",
                                       unaffected: "Your clip sequence and film are unchanged.")
            }
        }
    }

    /// Saves a table of the exported clips and their file names.
    func saveContentsFile() {
        commitPendingGesture()
        guard let filmURL, !includedClips.isEmpty else { return }
        let sequence = activeSequence, grade = preparedGrade(for: filmURL), options = ClipExportOptions(preset: presetID)
        let project = projectGeneration, filmGen = filmGeneration
        chapterActionTask?.cancel()
        chapterActionTask = Task { [weak self] in
            do {
                let rows = try await ClipContents.build(sequence, grade: grade, options: options)
                guard !Task.isCancelled, let self, self.isOpen,
                      self.projectGeneration == project, self.filmGeneration == filmGen else { return }
                self.chapterActionTask = nil
                guard !rows.isEmpty else {
                    self.workspace?.reportWorkflowStatus("No included clips can be exported with these settings.")
                    return
                }
                guard let destination = FileDialogService.chooseSaveURL(
                    title: "Save Contents File",
                    message: "Save a table of the clips, their times and their file names. It opens in Numbers or Excel.",
                    prompt: "Save",
                    defaultFileName: "\(filmURL.deletingPathExtension().lastPathComponent) Contents.csv",
                    allowedContentTypes: [.commaSeparatedText],
                    directoryURL: self.resolvedExportDirectory?.deletingLastPathComponent() ?? filmURL.deletingLastPathComponent()
                ) else { return }
                try ClipContents.write(rows, to: destination, overwrite: true)
                self.workspace?.succeeded(doing: "save the contents file")
                self.workspace?.reportWorkflowStatus("Saved contents file to \(destination.lastPathComponent).")
            } catch {
                guard !FailureText.isCancellation(error), !Task.isCancelled,
                      let self, self.isOpen,
                      self.projectGeneration == project, self.filmGeneration == filmGen else { return }
                self.chapterActionTask = nil
                self.workspace?.report(error, doing: "save the contents file",
                                       unaffected: "Your clip sequence and film are unchanged.")
            }
        }
    }

    private func resolveChapterListForAction(_ action: @escaping @MainActor (ClipChapterList) -> Void) {
        commitPendingGesture()
        guard let filmURL, !includedClips.isEmpty else { return }
        if let existing = chapterList, !planning {
            guard !existing.chapters.isEmpty else {
                workspace?.reportWorkflowStatus("No included clips appear in the edited film.")
                return
            }
            action(existing)
            return
        }
        let sequence = activeSequence
        let grade = preparedGrade(for: filmURL)
        let project = projectGeneration, filmGen = filmGeneration
        chapterActionTask?.cancel()
        chapterActionTask = Task { [weak self] in
            do {
                let built = try await ClipChapters.build(sequence, grade: grade)
                guard !Task.isCancelled, let self, self.isOpen,
                      self.projectGeneration == project, self.filmGeneration == filmGen else { return }
                self.chapterActionTask = nil
                self.chapterList = built
                self.workspace?.succeeded(doing: "build the chapter list")
                guard !built.chapters.isEmpty else {
                    self.workspace?.reportWorkflowStatus("No included clips appear in the edited film.")
                    return
                }
                action(built)
            } catch {
                guard !FailureText.isCancellation(error), !Task.isCancelled,
                      let self, self.isOpen,
                      self.projectGeneration == project, self.filmGeneration == filmGen else { return }
                self.chapterActionTask = nil
                self.workspace?.report(error, doing: "build the chapter list",
                                       unaffected: "Your clip sequence and film are unchanged.")
            }
        }
    }

    // MARK: - Keyboard & Viewer Playback

    func handleKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, !LuttySettings.shared.isRecordingShortcut, NSApp.modalWindow == nil,
              let window = event.window, window === NSApp.mainWindow, window.isKeyWindow, !(window is NSPanel),
              !window.isSheet, window.attachedSheet == nil else { return false }
        let textual = window.firstResponder as? NSTextView
        if textual?.isEditable == true || textual?.isFieldEditor == true { return false }
        if window.firstResponder is NSControl, event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           [49, 36, 48, 123, 124, 125, 126].contains(event.keyCode) { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch event.keyCode {
        case 53 where mods.isEmpty && !event.isARepeat: close(); return true
        case 126 where mods.isEmpty: selectAdjacent(delta: -1); return true
        case 125 where mods.isEmpty: selectAdjacent(delta: 1); return true
        case 126 where mods == .option: reorderSelected(by: -1); return true
        case 125 where mods == .option: reorderSelected(by: 1); return true
        case 51, 117:
            guard mods.isEmpty, !event.isARepeat, let id = selectedClipID else { return false }
            remove(id); return true
        default: return false
        }
    }

    func playInViewerUnavailableReason(for clip: SequenceClip) -> String? {
        guard let workspace, let filmURL else { return "Open a video first." }
        guard workspace.selection == filmURL, workspace.player.currentItem != nil else { return "Wait for the video to finish loading." }
        if workspace.grade.timeline.hasEdits,
           !(workspace.sourceDuration > 0 && workspace.grade.timeline.editedTime(forSourceTime: clip.start, sourceDuration: workspace.sourceDuration) != nil) {
            return "This clip’s start is cut out of the edited film."
        }
        return nil
    }

    func playInViewer(_ clip: SequenceClip) {
        guard let workspace, let filmURL, playInViewerUnavailableReason(for: clip) == nil else { return }
        let target: Double? = workspace.grade.timeline.hasEdits
            ? workspace.grade.timeline.editedTime(forSourceTime: clip.start, sourceDuration: workspace.sourceDuration) : clip.start
        guard let target else { return }
        returnFilmURL = filmURL; close(); workspace.scrub(to: target, precise: true)
        if !workspace.playing { workspace.togglePlayback() }
    }

    // MARK: - Film Info, Subtitles & Posters

    private func loadFilmInfo() {
        filmInfoTask?.cancel(); guard let filmURL else { return }
        if let workspace, workspace.selection == filmURL, workspace.isSourceDurationReady, workspace.sourceDuration > 0 {
            filmDuration = workspace.sourceDuration
        }
        let project = projectGeneration, filmGen = filmGeneration
        filmInfoTask = Task { [weak self] in
            guard let info = try? await GradeEngine.videoInfo(filmURL),
                  !Task.isCancelled, let self, self.projectGeneration == project, self.filmGeneration == filmGen else { return }
            self.filmDuration = info.duration; self.filmFPS = info.fps > 0 ? info.fps : 30
        }
    }

    private func loadSubtitleInfo() {
        subtitleTask?.cancel()
        guard let filmURL else {
            subtitleSource = nil
            checkingSubtitles = false
            return
        }
        checkingSubtitles = true
        let project = projectGeneration, filmGen = filmGeneration
        subtitleTask = Task { [weak self] in
            let source = await ClipCaptions.inspect(film: filmURL)
            guard !Task.isCancelled, let self,
                  self.projectGeneration == project, self.filmGeneration == filmGen else { return }
            let changed = self.subtitleSource != source
            self.subtitleSource = source
            self.checkingSubtitles = false
            if changed, self.activeSequence.captions {
                self.schedulePlanRefresh()
            }
        }
    }

    func poster(for clip: SequenceClip) -> CGImage? { posterKey(for: clip).flatMap { posterCache[$0] } }
    func rowAppeared(_ id: UUID) { visibleClipIDs.insert(id); scheduleVisiblePosters() }
    func rowDisappeared(_ id: UUID) { visibleClipIDs.remove(id); posterTasks.removeValue(forKey: id)?.cancel() }

    private func posterKey(for clip: SequenceClip) -> PosterKey? {
        canonicalFilmPath.map { PosterKey(path: $0, tenthSecond: Int((max(0, (clip.start + clip.end) / 2) * 10).rounded())) }
    }

    private nonisolated static func extractPoster(from assetTask: Task<AVURLAsset?, Never>, at seconds: Double) async -> CGImage? {
        guard let asset = await assetTask.value, !Task.isCancelled else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true; generator.maximumSize = CGSize(width: 240, height: 136)
        return try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }

    private func sharedPosterAssetTask(for url: URL) -> Task<AVURLAsset?, Never> {
        if let existing = posterAssetTask { return existing }
        let task = Task<AVURLAsset?, Never> {
            try? await MediaFormats.prepareVideoAsset(url)
        }
        posterAssetTask = task
        return task
    }

    private func scheduleVisiblePosters() {
        guard isOpen, let filmURL else { return }
        let assetTask = sharedPosterAssetTask(for: filmURL)
        for clip in activeClips where visibleClipIDs.contains(clip.id) {
            guard posterTasks.count < Self.maxConcurrentPosters else { break }
            guard posterTasks[clip.id] == nil, let key = posterKey(for: clip),
                  posterCache[key] == nil, !failedPosters.contains(key) else { continue }
            let mid = max(0, (clip.start + clip.end) / 2), project = projectGeneration, filmGen = filmGeneration, clipID = clip.id
            posterTasks[clipID] = Task { [weak self] in
                let image = await Self.extractPoster(from: assetTask, at: mid)
                guard !Task.isCancelled, let self, self.projectGeneration == project, self.filmGeneration == filmGen else { return }
                self.posterTasks[clipID] = nil
                if let image {
                    self.posterCache[key] = image; self.posterOrder.removeAll { $0 == key }; self.posterOrder.append(key)
                    while self.posterOrder.count > Self.posterCacheLimit { self.posterCache.removeValue(forKey: self.posterOrder.removeFirst()) }
                    self.posterRevision &+= 1
                } else { self.failedPosters.insert(key) }
                self.scheduleVisiblePosters()
            }
        }
    }

    private func cancelPosters() {
        for task in posterTasks.values { task.cancel() }
        posterTasks = [:]
        posterAssetTask?.cancel()
        posterAssetTask = nil
    }
    private func clearPosters() { cancelPosters(); posterCache = [:]; posterOrder = []; failedPosters = []; posterRevision &+= 1 }

    // MARK: - Export Planning & Export

    private func sequenceForExport() -> ClipSequence {
        var sequence = activeSequence
        if sequence.captions && subtitleSource?.isAvailable != true {
            sequence.captions = false
        }
        return sequence
    }

    /// Draws the selected clip's title card just as the export does.
    private func scheduleCardPreview() {
        cardPreviewTask?.cancel(); cardPreviewTask = nil
        var sequence = activeSequence
        sequence.captions = false
        guard isOpen, sequence.titleCard, let filmURL, let clip = selectedClip, clip.hasTitle else {
            cardPreviews = []; cardPreviewError = nil; cardPreviewClipID = nil; loadingCardPreview = false
            return
        }
        if cardPreviewClipID != clip.id { cardPreviews = []; cardPreviewError = nil; cardPreviewClipID = clip.id }
        loadingCardPreview = true
        let grade = preparedGrade(for: filmURL), options = ClipExportOptions(preset: presetID)
        let project = projectGeneration, filmGen = filmGeneration, clipID = clip.id
        cardPreviewTask = Task { [weak self, sequence] in
            try? await Task.sleep(for: .milliseconds(250)); guard !Task.isCancelled else { return }
            let result: Result<[ClipCardPreview], Error>
            do {
                result = .success(try await ClipExport.cardPreviews(sequence, clip: clipID, grade: grade, options: options))
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled, let self, self.projectGeneration == project,
                  self.filmGeneration == filmGen else { return }
            self.cardPreviewTask = nil; self.loadingCardPreview = false
            switch result {
            case .success(let previews):
                self.cardPreviews = previews; self.cardPreviewError = nil
            case .failure(let error):
                self.cardPreviews = []
                self.cardPreviewError = FailureText.isCancellation(error) ? nil : FailureText.plainReason(for: error)
            }
        }
    }

    func schedulePlanRefresh() {
        cancelPlan()
        scheduleCardPreview()
        let sequence = sequenceForExport()
        guard isOpen, let filmURL, let folder = resolvedExportDirectory, !sequence.clips.isEmpty else {
            plannedClips = []; chapterList = nil; planError = nil; return
        }
        let grade = preparedGrade(for: filmURL), options = ClipExportOptions(preset: presetID)
        let project = projectGeneration, filmGen = filmGeneration
        planGeneration &+= 1; let expected = planGeneration; planning = true
        planTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120)); guard !Task.isCancelled else { return }
            let planResult: Result<[PlannedClip], Error>
            do {
                planResult = .success(try await ClipExport.plan(sequence, grade: grade, to: folder, options: options))
            } catch {
                planResult = .failure(error)
            }
            guard !Task.isCancelled else { return }
            let chapters = try? await ClipChapters.build(sequence, grade: grade)
            guard !Task.isCancelled, let self, self.projectGeneration == project,
                  self.filmGeneration == filmGen, self.planGeneration == expected else { return }
            self.chapterList = chapters
            switch planResult {
            case .success(let planned):
                self.plannedClips = planned
                self.planError = nil
            case .failure(let error):
                self.plannedClips = []
                if !FailureText.isCancellation(error) {
                    self.planError = FailureText.plainReason(for: error)
                }
            }
            self.planning = false
        }
    }

    func chooseDestinationDirectoryPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.title = "Choose Export Folder"; panel.message = "Choose where exported clips will be saved."; panel.prompt = "Choose"
        panel.directoryURL = destinationDirectory ?? resolvedExportDirectory?.deletingLastPathComponent()
        if panel.runModal() == .OK, let folder = panel.url?.standardizedFileURL { destinationDirectory = folder }
    }

    func revealLastExportInFinder() {
        guard let completion = lastExportCompletion else { return }
        NSWorkspace.shared.activateFileViewerSelecting([completion.saved.first?.file ?? completion.folder])
    }

    func startExport() {
        commitPendingGesture()
        guard let workspace, let filmURL, let folder = resolvedExportDirectory, canExport else { return }
        let exportFilm = filmURL.standardizedFileURL
        let initialSequence = activeSequence
        let requestedCaptions = initialSequence.captions
        let options = ClipExportOptions(preset: presetID)
        let plannedFileTotal = plannedClips.isEmpty ? includedClips.count * initialSequence.shapes.count : plannedClips.count
        let project = projectGeneration, filmGen = filmGeneration
        exportError = nil; lastExportCompletion = nil; exportedCount = 0; exportTotal = plannedFileTotal
        exportFraction = 0; exporting = true; exportingFilmURL = exportFilm
        let filmName = exportFilm.lastPathComponent
        let jobID = workspace.jobs.start(
            "Export Clips from \(filmName)", kind: .export, detail: folder.lastPathComponent, outputURL: folder,
            scope: filmName, sourceDestination: .exportQueue, cancellation: { [weak self] in self?.cancelExport() }
        )
        exportTask = Task { [weak self] in
            do {
                var sequence = initialSequence
                var captionsUnavailable = false
                if requestedCaptions {
                    let subtitlesAvailable: Bool
                    if let self, self.projectGeneration == project, self.filmGeneration == filmGen,
                       let inspected = self.subtitleSource, !self.checkingSubtitles {
                        subtitlesAvailable = inspected.isAvailable
                    } else {
                        let inspected = await ClipCaptions.inspect(film: exportFilm)
                        try Task.checkCancellation()
                        if let self, self.projectGeneration == project, self.filmGeneration == filmGen,
                           self.subtitleSource == nil {
                            self.subtitleSource = inspected
                            self.checkingSubtitles = false
                        }
                        subtitlesAvailable = inspected.isAvailable
                    }
                    if !subtitlesAvailable {
                        sequence.captions = false
                        captionsUnavailable = true
                    }
                }

                var grade = self?.preparedGrade(for: exportFilm) ?? workspace.resolvedGrade(for: exportFilm)
                if grade.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }),
                   workspace.cachedTextTokenMetadata(for: exportFilm) == nil {
                    _ = await workspace.readTextTokenMetadata([exportFilm])
                    try Task.checkCancellation()
                    grade = self?.preparedGrade(for: exportFilm) ?? workspace.resolvedGrade(for: exportFilm)
                }

                let progress: @Sendable (Int, Int, Double) async -> Void = { [weak self] done, count, fraction in
                    await self?.exportProgressed(done, of: count, fraction: fraction, job: jobID, project: project)
                }
                let result = try await ClipExport.run(sequence, grade: grade, to: folder, options: options, progress: progress)
                try Task.checkCancellation()
                guard let self, self.projectGeneration == project else {
                    workspace.jobs.finish(jobID, state: .cancelled, detail: "Cancelled")
                    return
                }
                let captionsReadFailed = requestedCaptions && !captionsUnavailable
                    && !result.saved.isEmpty
                    && result.saved.allSatisfy { $0.captionsFile == nil }
                    && result.saved.contains { $0.captionsNote?.hasPrefix("No captions will be written:") == true }
                let captionsOmitted = captionsUnavailable || captionsReadFailed
                let completion = ExportCompletion(
                    folder: folder, saved: result.saved, failed: result.failed, captionsOmitted: captionsOmitted
                )
                self.exportEnded(completion, project: project)
                let count = result.saved.count
                let captionCount = result.saved.count { $0.captionsFile != nil }
                let noun = count == 1 ? "file" : "files"
                let captionPart: String
                if captionCount > 0 {
                    captionPart = " and \(captionCount) .srt"
                } else if captionsOmitted && count > 0 {
                    captionPart = " (no captions written)"
                } else {
                    captionPart = ""
                }
                let detail = result.failed.isEmpty
                    ? "Saved \(count) \(noun)\(captionPart)"
                    : "Saved \(count) \(noun)\(captionPart), \(result.failed.count) failed"
                let revealURL = result.saved.first?.file ?? folder
                workspace.jobs.finish(
                    jobID, state: count == 0 && !result.failed.isEmpty ? .failed : .completed, detail: detail, outputURL: folder,
                    attachment: ActivityAttachment(resultCount: count),
                    actions: ActivityRowActions(onReveal: { NSWorkspace.shared.activateFileViewerSelecting([revealURL]) })
                )
                workspace.succeeded(doing: "export the clip sequence")
                luttyAnnounce("\(detail) in \(folder.lastPathComponent)")
            } catch {
                let matchedActiveFilm = self?.isExportingActiveFilm == true
                self?.exportEnded(nil, project: project)
                if FailureText.isCancellation(error) || Task.isCancelled {
                    workspace.jobs.finish(jobID, state: .cancelled, detail: "Cancelled")
                } else if let self, self.projectGeneration == project {
                    if matchedActiveFilm {
                        self.exportError = FailureText.plainReason(for: error)
                    }
                    workspace.report(error, doing: "export the clip sequence",
                                     unaffected: "Your clip sequence and film are unchanged.", job: jobID)
                } else {
                    workspace.jobs.finish(jobID, state: .cancelled, detail: "Cancelled")
                }
            }
        }
    }

    private func exportProgressed(_ done: Int, of count: Int, fraction: Double, job: UUID, project: Int) {
        let clamped = fraction.isFinite ? min(1, max(0, fraction)) : 0
        if project == projectGeneration && isExportingActiveFilm {
            exportedCount = done; exportTotal = count; exportFraction = clamped
        }
        let unit = count == 1 ? "file" : "files"
        workspace?.jobs.updateFraction(job, fraction: clamped, detail: count > 0 ? "Exporting \(done) of \(count) \(unit)" : "Exporting")
    }

    private func exportEnded(_ completion: ExportCompletion?, project: Int) {
        guard project == projectGeneration else { return }
        let matchedActiveFilm = isExportingActiveFilm
        exporting = false; exportTask = nil; exportingFilmURL = nil
        if matchedActiveFilm {
            lastExportCompletion = completion
            if isOpen { schedulePlanRefresh() }
        }
    }

    func cancelExport() { exportTask?.cancel() }
    func cancelExportAndWait() async { guard let task = exportTask else { return }; task.cancel(); await task.value }

    // MARK: - Cleanup & Helpers

    private func resetFilmState() {
        selectedClipID = nil; sheet = nil; findNotice = nil; titleNotice = nil; exportError = nil; lastExportCompletion = nil
        plannedClips = []; chapterList = nil; planError = nil; filmDuration = 0; filmFPS = 30
        subtitleSource = nil; checkingSubtitles = false; clearPosters()
    }
    private func cancelPlan() {
        planTask?.cancel(); planTask = nil; planning = false
        cardPreviewTask?.cancel(); cardPreviewTask = nil; loadingCardPreview = false
    }
    private func cancelFilmScopedTasks() {
        cancelPosters(); filmInfoTask?.cancel(); filmInfoTask = nil
        subtitleTask?.cancel(); subtitleTask = nil; checkingSubtitles = false
        chapterActionTask?.cancel(); chapterActionTask = nil
        findTask?.cancel(); findTask = nil; finding = false; cancelSuggestTitles(); cancelPlan()
    }
    func cancelAllTasks() {
        projectGeneration += 1; filmGeneration += 1; cancelFilmScopedTasks()
        gestureCommitTask?.cancel(); gestureCommitTask = nil; exportTask?.cancel(); exportTask = nil
        exporting = false; exportingFilmURL = nil
        exportedCount = 0; exportTotal = 0; exportFraction = 0
    }

    private func preparedGrade(for url: URL) -> Grade {
        guard let workspace else { return Grade() }
        var decision = workspace.resolvedGrade(for: url)
        if decision.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
            decision.textTokenContext = workspace.textTokenContext(for: url)
        }
        return decision
    }

    static func formatLength(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        if clamped < 60 { return String(format: "%.1f s", clamped) }
        let mins = Int(clamped) / 60
        return String(format: "%d:%04.1f", mins, clamped - Double(mins * 60))
    }
}

extension ClipSplit {
    var displayTitle: String { switch self { case .moments: "Moments"; case .silence: "Silence"; case .manual: "By Hand" } }
    var tooltipDetail: String {
        switch self {
        case .moments: "Split this video using its detected moments."
        case .silence: "Split this video at quiet pauses in speech or sound."
        case .manual: "Build the clip list yourself, or add ranges by hand."
        }
    }
}

extension ClipRules.ShortClips {
    var displayTitle: String { switch self { case .merge: "Join"; case .drop: "Leave out" } }
    var tooltipDetail: String {
        switch self {
        case .merge: "Join clips shorter than Shortest clip onto a neighbour."
        case .drop: "Leave out clips shorter than Shortest clip."
        }
    }
}

@MainActor
extension Workspace {
    /// The single selected video when one video is targeted for Clip Sequence, or nil.
    var singleSelectedVideoForClips: URL? {
        if clipsActive, let film = clips.filmURL { return film }
        if batchSelection.count > 1 { return nil }
        let target = batchSelection.count == 1 ? batchSelection.first : selection
        guard let target, GradeEngine.isVideo(target) else { return nil }
        return target
    }
}
