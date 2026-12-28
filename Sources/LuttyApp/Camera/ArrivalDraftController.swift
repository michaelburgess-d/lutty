import AppKit
import Combine
import Foundation
import LuttyAppServices
import LuttyCamera
import LuttyCore
import LuttyDesignSystem
import LuttyFoundation
import LuttyProject
import LuttySettings

/// Thin main-actor shell over `ArrivalDraftWorker`: serialises settings, pause, and stop events through one ordered
/// stream, and publishes quiet notices and Settings problem banners without taking focus or changing the page.
@MainActor
final class ArrivalDraftController: ObservableObject {
    enum Notice: Equatable {
        case ready(count: Int, detail: String)
        case problem(sourceTitle: String, reason: String)
    }

    enum SettingKeys {
        static let card = "camera.drafts.card"
        static let photos = "camera.drafts.photos"
        static let folderEnabled = "camera.drafts.folder.enabled"
        static let folderPath = "camera.drafts.folder.path"
    }

    private enum Command: Sendable { case config, pause, stop }

    @Published private(set) var notice: Notice?
    @Published private(set) var sourceProblems: [ArrivalSourceFailure] = []
    @Published private(set) var photosAccess: PhotosAccess

    private unowned let workspace: Workspace
    private let services: CameraDeskServices
    private let store: ArrivalDraftStore
    private var hasStarted = false, lastSentPaused = false
    private var commandContinuation: AsyncStream<Command>.Continuation?
    private var commandTask: Task<Void, Never>?, noticeDismissTask: Task<Void, Never>?
    private var observers: Set<AnyCancellable> = []

    init(workspace: Workspace, services: CameraDeskServices, store: ArrivalDraftStore = .standard) {
        self.workspace = workspace; self.services = services; self.store = store
        self.photosAccess = services.photos.access()
    }

    /// Starts watching enabled sources. Call only on a normal launch (never in captures, tutorials or CLI routes).
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        photosAccess = services.photos.access()

        let worker = makeWorker()
        let (stream, continuation) = AsyncStream<Command>.makeStream()
        commandContinuation = continuation

        LuttySettings.shared.objectWillChange.receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.send(.config) } }
            .store(in: &observers)

        let pauseTriggers: [AnyPublisher<Void, Never>] = workspace.backgroundAnalysisPauseTriggers + [
            workspace.jobs.$entries.map { Set($0.lazy.filter(\.state.isInFlight).map(\.id)) }
                .removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).map { _ in () }.eraseToAnyPublisher(),
            NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification).map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(pauseTriggers).receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.pushPauseIfChanged() } }
            .store(in: &observers)

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.refreshPhotosAccess() } }
            .store(in: &observers)

        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.stop() } }
            .store(in: &observers)

        commandTask = Task { [weak self] in
            await worker.start()
            guard let self, !Task.isCancelled else { await worker.stop(); return }
            let paused = self.isPaused; self.lastSentPaused = paused
            await worker.setPaused(paused)
            await worker.apply(self.currentConfig())
            for await command in stream {
                if Task.isCancelled { break }
                switch command {
                case .config: await worker.apply(self.currentConfig())
                case .pause: await worker.setPaused(self.isPaused)
                case .stop: await worker.stop(); return
                }
            }
            await worker.stop()
        }
    }

    func stop() {
        noticeDismissTask?.cancel(); noticeDismissTask = nil
        observers.removeAll(); hasStarted = false
        commandContinuation?.yield(.stop); commandContinuation?.finish(); commandContinuation = nil
        commandTask?.cancel(); commandTask = nil
    }

    func setPhotosEnabled(_ enabled: Bool) {
        _ = try? LuttySettings.shared.setValue(.bool(enabled), forKey: SettingKeys.photos)
        guard enabled else { send(.config); return }
        photosAccess = services.photos.access()
        if photosAccess == .notAsked { requestPhotosAccess() } else { send(.config) }
    }

    func requestPhotosAccess() {
        let photos = services.photos
        Task { [weak self] in
            let granted = await photos.requestAccess()
            guard let self else { return }
            self.photosAccess = granted; self.send(.config)
        }
    }

    func showDrafts() {
        dismissNotice()
        if workspace.cameraDesk.isOpen { workspace.cameraDesk.leave() }
        Task { await workspace.refreshProjectHubState() }
        if workspace.hasActiveProject { workspace.presentNewProjectHub() }
        else if [.settings, .help, .updates].contains(workspace.page) { workspace.page = .media }
    }

    func openCameraSettings() {
        dismissNotice()
        workspace.requestedSettingsSection = .interface; workspace.page = .settings
        workspace.showLayoutRegion(.inspector)
        LuttySectionRegistry.open("settings.interface.camera")
    }

    func dismissNotice() { noticeDismissTask?.cancel(); noticeDismissTask = nil; notice = nil }

    var isPaused: Bool {
        if LiveRecordLink.shared.pauseReason != nil { return true }
        let record = RecordWorkspace.loaded
        if record?.blocksQuit == true || record?.stream.isOnAir == true || workspace.hasPendingExports { return true }
        let process = ProcessInfo.processInfo
        return process.isLowPowerModeEnabled || process.thermalState == .serious || process.thermalState == .critical
    }

    private func currentConfig() -> ArrivalSourceConfig {
        let s = SettingsStore.shared
        return ArrivalSourceConfig(
            cardOn: s.bool(for: SettingKeys.card), photosOn: s.bool(for: SettingKeys.photos),
            photosCanRead: photosAccess.canRead, folderOn: s.bool(for: SettingKeys.folderEnabled),
            folderPath: s.optionalString(for: SettingKeys.folderPath)
        )
    }

    private func send(_ command: Command) { if hasStarted { commandContinuation?.yield(command) } }

    private func refreshPhotosAccess() {
        guard hasStarted else { return }
        let latest = services.photos.access()
        if latest != photosAccess { photosAccess = latest }
        send(.config)
    }

    private func pushPauseIfChanged() {
        guard hasStarted else { return }
        let paused = isPaused
        guard paused != lastSentPaused else { return }
        lastSentPaused = paused; send(.pause)
    }

    private func makeWorker() -> ArrivalDraftWorker {
        let services = services, store = store
        let draftsDir = ProjectDraftStore.draftsDirectory(), projectsDir = ProjectDraftStore.defaultProjectsDirectory()

        let createDraft: @Sendable (ArrivalDraftRequest) async throws -> ArrivalCreatedDraft = { request in
            let defaults = services.defaults
            let look = ArrivalDraftMaker.resolveLook(explicit: nil, defaults: defaults)
            let target = ArrivalDraftMaker.resolveTarget(explicit: nil, defaults: defaults)
            let savedMarks = await services.marks.all()
            let starredPaths = Set(zip(request.items, request.files).compactMap { item, url -> String? in
                MediaMark(chosen: savedMarks[item.id], cameraStars: item.rating) == .pick
                    ? LibraryPathKey.normalizedFilePath(url.standardizedFileURL.path) : nil
            })
            let prepared = try await ArrivalDraftMaker.createDraft(
                sourceTitle: request.sourceTitles.count > 1 ? "Mixed shoot" : request.source.title,
                sourcePhrase: request.sourceTitles.count > 1 ? request.sourceTitles.joined(separator: " and ") : request.source.phrase,
                media: request.files, starredPaths: starredPaths,
                companions: request.companions, offsets: request.offsets, ratings: request.items.map(\.rating),
                suggestionLimit: request.reason == .shoot ? request.suggestionLimit : nil, reel: false,
                fiveStarOnly: request.reason == .fiveStars, skippedIncompleteCount: request.skippedGrowingCount,
                projectID: request.projectID, look: look, target: target, now: request.now, draftsDirectory: draftsDir
            )
            return ArrivalCreatedDraft(
                projectID: prepared.projectID, name: prepared.name, packageURL: prepared.packageURL,
                asked: prepared.asked, decided: prepared.decided, ready: prepared.ready,
                look: prepared.look, target: prepared.target, missing: prepared.missing
            )
        }
        return ArrivalDraftWorker(dependencies: ArrivalDraftWorker.Dependencies(
            store: store, history: services.history, marks: services.marks,
            watcher: services.watcher, cardRoll: { volume in services.cardRoll([volume]) }, photos: services.photos,
            canOpenFile: { GradeEngine.isStill($0) || GradeEngine.isVideo($0) },
            draftExists: { ArrivalDraftMaker.projectExists(id: $0, draftsDirectory: draftsDir, projectsDirectory: projectsDir) },
            createDraft: createDraft,
            describeError: { FailureText.cameraReason(for: $0, doing: "prepare a draft from \($1.phrase)") },
            startFolderWatch: { folderURL, initialKnown, onChange in
                let watcher = FolderWatcher(folder: folderURL, includeSubfolders: false, initialKnownURLs: initialKnown) { _ in onChange() }
                guard watcher.start() else { return nil }
                return { watcher.stop() }
            },
            onEvent: { [weak self] event in await self?.handleWorkerEvent(event) }
        ))
    }

    private func handleWorkerEvent(_ event: ArrivalWorkerEvent) async {
        switch event {
        case .problems(let problems): sourceProblems = problems
        case .created(let draft):
            await workspace.refreshProjectHubState()
            let nextCount = if case .ready(let existing, _) = notice { existing + 1 } else { 1 }
            showNotice(.ready(count: nextCount, detail: draft.asked), duration: .seconds(12))
            luttyAnnounce(nextCount == 1 ? "A draft is ready." : "\(nextCount) drafts are ready.", group: "arrival-draft")
        case .problem(let sourceTitle, let reason):
            showNotice(.problem(sourceTitle: sourceTitle, reason: reason), duration: .seconds(20))
        }
    }

    private func showNotice(_ newNotice: Notice, duration: Duration) {
        notice = newNotice; noticeDismissTask?.cancel()
        noticeDismissTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            if !Task.isCancelled { self?.notice = nil }
        }
    }
}
