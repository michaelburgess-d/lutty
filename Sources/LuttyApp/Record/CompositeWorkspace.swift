import AppKit
import AVFoundation
import Combine
import CoreMedia
import Foundation
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Manual focus-region presets for `CompositeScene.focusRegion` (Plan 80 Stage 1).
enum CompositeFocusRegionPreset: String, CaseIterable, Identifiable {
    case full = "Full Frame"
    case center = "Center Zoom (60%)"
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
        let label: String
        let project: CompositeProject
        let selectedSceneID: String?
        let selectedSourceID: String?
    }

    private let jobs: BackgroundJobs
    let playback = CompositePlaybackEngine()

    @Published private(set) var project: CompositeProject
    @Published private(set) var plan: CompositePlan?
    @Published private(set) var planError: String?
    @Published var selectedSceneID: String?
    @Published var selectedSourceID: String?
    @Published private(set) var sourceDurations: [String: CMTime] = [:]
    @Published private(set) var isProbingSources = false
    @Published private(set) var isExporting = false
    @Published private(set) var exportProgress: Double = 0
    @Published private(set) var lastExportURL: URL?
    @Published private(set) var exportError: String?
    @Published private(set) var notice: String?
    @Published private(set) var thumbnailRevision = 0

    // Undo / redo state (bounded at 100 snapshots)
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var undoTitle: String?
    @Published private(set) var redoTitle: String?

    private var undoStack: [HistorySnapshot] = []
    private var redoStack: [HistorySnapshot] = []
    private let maxUndoDepth = 100

    private var playbackCancellables: Set<AnyCancellable> = []
    private var loadedProjectDirectory: URL?
    private var probeTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var exportJobID: UUID?

    /// Bridges per-file saved grades/timelines/audio edits from `Workspace` into Composite preview & export.
    var sourceEditsProvider: (([CompositeSource]) -> [String: CompositeSourceEditOverrides])?
    /// Notifies `Workspace` to persist `CompositeProject` into `LibrarySnapshot.compositeProjects`.
    var onProjectChanged: ((CompositeProject) -> Void)?
    /// Synchronizes layout selection back to `RecordWorkspace` (Capture/Composite share one project).
    var onLayoutSynced: ((String) -> Void)?
    /// Reports committed Composite mutations as Automation steps when workflow recording is active.
    var onAutomationStep: ((AutomationCompositeStep) -> Void)?
    /// Persists camera `ClipMoments` extracted from Capture marks onto the camera file in `Workspace`.
    var onCameraMomentsExtracted: ((URL, ClipMoments) -> Void)?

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
        playback.$isLoading.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &playbackCancellables)
        playback.$loadError.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &playbackCancellables)
        playback.$duration.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &playbackCancellables)
        playback.$halfScaleActive.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &playbackCancellables)
        playback.$thumbnailRevision.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.thumbnailRevision &+= 1 }
            .store(in: &playbackCancellables)
        playback.$activeSceneID.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &playbackCancellables)
        replan(notifyPersistence: false)
    }

    // MARK: - Playback & Active State Accessors

    var currentTime: Double { playback.currentTime }
    var duration: Double { playback.duration }
    var isPlaying: Bool { playback.isPlaying }
    var canTogglePlayback: Bool { duration > 0 }

    func togglePlayback() { playback.togglePlayback() }
    func play() { playback.play() }
    func pause() { playback.pause() }
    func seek(to seconds: Double) { playback.seek(to: seconds) }
    func stepFrames(_ delta: Int) { playback.stepFrames(delta) }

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
        project.layout(forID: activeLayoutID)?.name ?? "Presenter"
    }

    var activeFocusLabel: String {
        guard let focusID = activeSceneAtPlayhead?.focusSourceID,
              let src = project.source(forID: focusID) else {
            return "None"
        }
        return Self.displayLabel(for: src)
    }

    var tokenContext: TextTokenContext {
        TextTokenContext(
            fileName: project.name,
            captureDate: Date()
        )
    }

    var baseDirectory: URL? {
        if let sessionDir = project.sourceSessionDirectory,
           !sessionDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: sessionDir, isDirectory: true).standardizedFileURL
        }
        return loadedProjectDirectory
    }

    // MARK: - Undo / Redo

    func undo() {
        guard let snapshot = undoStack.popLast() else { return }
        redoStack.append(HistorySnapshot(
            label: snapshot.label,
            project: project,
            selectedSceneID: selectedSceneID,
            selectedSourceID: selectedSourceID
        ))
        project = snapshot.project
        selectedSceneID = snapshot.selectedSceneID
        selectedSourceID = snapshot.selectedSourceID
        syncHistoryFlags()
        replan(notifyPersistence: true)
        notice = "Undid \(snapshot.label)."
    }

    func redo() {
        guard let snapshot = redoStack.popLast() else { return }
        undoStack.append(HistorySnapshot(
            label: snapshot.label,
            project: project,
            selectedSceneID: selectedSceneID,
            selectedSourceID: selectedSourceID
        ))
        project = snapshot.project
        selectedSceneID = snapshot.selectedSceneID
        selectedSourceID = snapshot.selectedSourceID
        syncHistoryFlags()
        replan(notifyPersistence: true)
        notice = "Redid \(snapshot.label)."
    }

    private func commit(_ label: String, _ mutate: (inout CompositeProject) -> Void) {
        var next = project
        mutate(&next)
        guard next != project else { return }

        undoStack.append(HistorySnapshot(
            label: label,
            project: project,
            selectedSceneID: selectedSceneID,
            selectedSourceID: selectedSourceID
        ))
        if undoStack.count > maxUndoDepth {
            undoStack.removeFirst(undoStack.count - maxUndoDepth)
        }
        redoStack.removeAll()

        project = next
        repairSelection()
        syncHistoryFlags()
        replan(notifyPersistence: true)
    }

    private func syncHistoryFlags() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        undoTitle = undoStack.last.map { "Undo \($0.label)" }
        redoTitle = redoStack.last.map { "Redo \($0.label)" }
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
    }

    // MARK: - Capture Sync & Handover

    /// Keeps Capture's layout choice in sync when Composite still has a fresh/empty project.
    func syncLayoutFromCapture(_ layoutID: String) {
        guard CompositeLayout.builtIn(id: layoutID) != nil else { return }
        guard project.sources.isEmpty, project.scenes.count == 1,
              project.scenes[0].layoutID != layoutID else { return }
        var updated = project
        updated.scenes[0].layoutID = layoutID
        if layoutID == "title-card" && updated.scenes[0].titleCard == nil {
            updated.scenes[0].titleCard = CompositeTitleCard(title: updated.name)
        } else if layoutID != "title-card" {
            updated.scenes[0].titleCard = nil
        }
        project = updated
        replan(notifyPersistence: false)
    }

    /// Loads a finished Capture take from disk via `CompositeProject.fromSession(at:)` into Composite.
    func openFromSession(at takeDirectory: URL) async {
        pause()
        notice = nil
        exportError = nil
        do {
            let loaded = try await CompositeProject.fromSession(at: takeDirectory)
            loadedProjectDirectory = nil
            commit("Open Take in Composite") { $0 = loaded }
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
            notice = "Loaded \(loaded.name) (\(loaded.sources.count) sources, \(loaded.scenes.count) \(loaded.scenes.count == 1 ? "scene" : "scenes"))."
        } catch {
            planError = error.localizedDescription
            notice = "Could not open take in Composite: \(error.localizedDescription)"
        }
    }

    /// Restores a saved `CompositeProject` from `LibrarySnapshot` without recording an undo step.
    func loadSavedProject(_ saved: CompositeProject) {
        guard (try? saved.validate()) != nil else { return }
        pause()
        loadedProjectDirectory = nil
        undoStack.removeAll()
        redoStack.removeAll()
        syncHistoryFlags()
        project = saved
        repairSelection()
        replan(notifyPersistence: false)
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
            commit("Cycle Focus") { proj in
                proj = proj.cyclingFocus(at: atTime)
            }
            selectedSceneID = project.scene(at: atTime)?.id ?? project.scenes.last?.id
        } else {
            let cutStart = selectedScene?.startSeconds ?? 0
            commit("Cycle Focus") { proj in
                proj = proj.cyclingFocus(at: cutStart)
            }
        }
    }

    /// Splits / cuts a new scene at the current playhead (`b` key), inheriting the active layout and focus.
    func cutSceneAtPlayhead() {
        let atTime = currentTime
        let active = activeSceneAtPlayhead
        let layoutID = active?.layoutID ?? "presenter"
        commit("Cut Scene") { proj in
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

    func updateSelectedScene(_ label: String, _ mutate: (inout CompositeScene) -> Void) {
        guard let targetID = selectedScene?.id,
              let idx = project.scenes.firstIndex(where: { $0.id == targetID }) else { return }
        commit(label) { proj in
            guard proj.scenes.indices.contains(idx) else { return }
            mutate(&proj.scenes[idx])
        }
    }

    func deleteScene(id sceneID: String) {
        guard project.scenes.count > 1,
              let idx = project.scenes.firstIndex(where: { $0.id == sceneID }) else { return }
        commit("Delete Scene") { proj in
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

    func updateSelectedTitleCard(_ mutate: (inout CompositeTitleCard) -> Void) {
        guard let scene = selectedScene, scene.layoutID == "title-card" || scene.titleCard != nil else { return }
        updateSelectedScene("Edit Title Card") { scene in
            var card = scene.titleCard ?? CompositeTitleCard(title: self.project.name)
            mutate(&card)
            scene.titleCard = card
            if scene.name == nil || scene.name == "Title Card" || scene.name != card.title {
                scene.name = card.title.isEmpty ? "Title Card" : card.title
            }
        }
    }

    // MARK: - Redo Marker Cut-Back

    func cutBackToRedoMarker(_ markerID: String? = nil) {
        guard !project.redoMarkers.isEmpty else { return }
        commit("Cut Back to Redo Marker") { proj in
            proj = proj.cuttingBackToRedoMarker(markerID)
        }
        seek(to: 0)
        notice = "Cut composition back to the redo marker."
    }

    // MARK: - Sources Management

    func presentAddSourcesPanel() {
        let panel = NSOpenPanel()
        panel.message = "Choose video, image, or audio files to add to Composite"
        panel.allowedContentTypes = [.movie, .image, .audio]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        addSourceFiles(panel.urls)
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

            let id = Self.uniqueSourceID(for: role, existing: existingIDs)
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

    func removeSource(id sourceID: String) {
        commit("Remove Source") { proj in
            proj = proj.removingSource(id: sourceID)
        }
    }

    func setSourceRole(id sourceID: String, role: CompositeSourceRole) {
        guard let idx = project.sources.firstIndex(where: { $0.id == sourceID }),
              project.sources[idx].role != role else { return }
        commit("Change Source Role") { proj in
            proj.sources[idx].role = role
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

    // MARK: - Output Settings

    func setCanvasPreset(_ preset: CompositeCanvasPreset) {
        let size = preset.size
        guard project.output.width != size.width || project.output.height != size.height else { return }
        let before = project.output
        commit("Change Canvas Size") { proj in
            proj.output.width = size.width
            proj.output.height = size.height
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
        if let firstLayout = project.scenes.first?.layoutID {
            onLayoutSynced?(firstLayout)
        }
        notice = "Applied \(label)."
    }

    private func emitAutomationStep(_ title: String, change: AutomationCompositeStep.Change) {
        guard !isReplayingAutomation else { return }
        onAutomationStep?(AutomationCompositeStep(title: title, change: change))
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
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = Self.sanitizedFileName(project.name) + ".composite.json"
        panel.message = "Save this Composite project as JSON (compatible with lutty-cli composite)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try project.save(to: url)
            notice = "Saved project to \(url.lastPathComponent)."
        } catch {
            notice = "Could not save project: \(error.localizedDescription)"
        }
    }

    func presentLoadProjectJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Open a saved Composite project JSON file."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let loaded = try CompositeProject.load(from: url)
            pause()
            loadedProjectDirectory = url.deletingLastPathComponent().standardizedFileURL
            commit("Open Composite Project") { $0 = loaded }
            selectedSceneID = loaded.scenes.first?.id
            selectedSourceID = loaded.sources.first?.id
            seek(to: 0)
            probeAllSources()
            notice = "Opened \(url.lastPathComponent)."
        } catch {
            notice = "Could not open project: \(error.localizedDescription)"
        }
    }

    // MARK: - Offline Export (BackgroundJobs .composite)

    func presentExportVideoPanel() {
        guard !isExporting, let plan, plan.duration > .zero else { return }
        let panel = NSSavePanel()
        let ext = project.output.container == .mov ? "mov" : "mp4"
        panel.allowedContentTypes = project.output.container == .mov ? [.quickTimeMovie] : [.mpeg4Movie]
        panel.nameFieldStringValue = Self.sanitizedFileName(project.name) + "." + ext
        panel.message = "Export composed video using Lutty’s exact Composite renderer."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportVideo(to: url)
    }

    /// Runs offline export via `CompositeRender.export(...)` tracked in `BackgroundJobs` as `.composite`.
    func exportVideo(
        to destination: URL,
        planOverride: CompositePlan? = nil,
        titleOverride: String? = nil,
        baseDirectoryOverride: URL? = nil
    ) {
        guard !isExporting else { return }
        guard let targetPlan = planOverride ?? plan, targetPlan.duration > .zero else {
            exportError = "Add a source or title card before exporting."
            return
        }

        let jobTitle = titleOverride ?? "Export \(targetPlan.project.name)"
        let edits = sourceEditsProvider?(targetPlan.project.sources) ?? [:]
        let effectiveBase = baseDirectoryOverride ?? baseDirectory
        let context = tokenContext

        isExporting = true
        exportProgress = 0
        exportError = nil

        let jobID = jobs.start(jobTitle, kind: .composite, detail: "Preparing…")
        exportJobID = jobID

        let work = Task.detached(priority: .userInitiated) { [jobs] () -> Result<CompositionExportResult, Error> in
            do {
                let result = try await CompositeRender.export(
                    plan: targetPlan,
                    to: destination,
                    baseDirectory: effectiveBase,
                    sourceEdits: edits,
                    tokenContext: context,
                    progress: { fraction in
                        await MainActor.run {
                            jobs.updateFraction(
                                jobID,
                                fraction: fraction,
                                detail: "\(Int((fraction * 100).rounded()))%"
                            )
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
            // Mirror live fraction from BackgroundJobs for local inspector bar while running.
            let mirror = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    if let self, let entry = self.jobs.entries.first(where: { $0.id == jobID }),
                       let frac = entry.fraction {
                        self.exportProgress = frac
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            let outcome = await work.value
            mirror.cancel()
            guard let self else { return }
            self.isExporting = false
            self.exportTask = nil
            self.exportJobID = nil

            switch outcome {
            case .success(let result):
                self.exportProgress = 1.0
                self.lastExportURL = result.destination
                self.notice = "Exported \(result.destination.lastPathComponent)."
                self.jobs.finish(jobID, state: .completed, detail: result.destination.lastPathComponent)
            case .failure(let error):
                if error is CancellationError {
                    self.notice = "Composite export cancelled."
                    self.jobs.finish(jobID, state: .cancelled, detail: "Cancelled")
                } else {
                    self.exportError = error.localizedDescription
                    self.jobs.finish(jobID, state: .failed, detail: error.localizedDescription)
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
        do {
            let compiled = try CompositePlanner.plan(
                project,
                sourceDurations: sourceDurations,
                sourceEdits: edits
            )
            plan = compiled
            planError = nil
            playback.update(
                plan: compiled,
                sourceEdits: edits,
                baseDirectory: baseDirectory,
                tokenContext: tokenContext
            )
            thumbnailRevision &+= 1
        } catch {
            plan = nil
            planError = error.localizedDescription
            playback.update(plan: nil)
        }
        if notifyPersistence {
            onProjectChanged?(project)
        }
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
            var projectChanged = false
            var updated = self.project
            for idx in updated.sources.indices {
                let id = updated.sources[idx].id
                guard let info = probed[id] else { continue }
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
            if !result.failures.isEmpty {
                let names = result.failures.map(\.sourceID).joined(separator: ", ")
                self.notice = "Could not inspect source media: \(names)."
            }
            self.sourceDurations = durations
            if projectChanged {
                self.project = updated
            }
            self.replan(notifyPersistence: projectChanged)
        }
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
        guard seconds.isFinite else { return "0:00.0" }
        let clamped = max(0, seconds)
        let mins = Int(clamped) / 60
        let secs = clamped - Double(mins * 60)
        return String(format: "%d:%04.1f", mins, secs)
    }

    static func offsetText(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0.00s" }
        if abs(seconds) < 0.0005 { return "0.00s" }
        return String(format: "%+.2fs", seconds)
    }

    private static func uniqueSourceID(for role: CompositeSourceRole, existing: Set<String>) -> String {
        let base = role.rawValue
        if !existing.contains(base) { return base }
        var n = 2
        while existing.contains("\(base)-\(n)") { n += 1 }
        return "\(base)-\(n)"
    }

    private static func sanitizedFileName(_ raw: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?*\"<>|")
        let cleaned = raw.components(separatedBy: bad).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Composite" : cleaned
    }
}
