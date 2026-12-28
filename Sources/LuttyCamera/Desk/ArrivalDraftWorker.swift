import Darwin
import Foundation
import LuttyFoundation

public enum ArrivalWorkerSource: Hashable, Sendable {
    case card(URL), iphone, photos, folder(URL)

    public var kind: ArrivalSourceKind {
        switch self {
        case .card: .card
        case .iphone: .iphone
        case .photos: .photos
        case .folder: .folder
        }
    }
}

public enum ArrivalWorkerEvent: Sendable {
    case problems([ArrivalSourceFailure])
    case created(ArrivalCreatedDraft)
    case problem(sourceTitle: String, reason: String)
}

public struct ArrivalSourceConfig: Equatable, Sendable {
    public var cardOn = false, photosOn = false, photosCanRead = false, folderOn = false
    public var folderPath: String?

    public init(
        cardOn: Bool = false, photosOn: Bool = false, photosCanRead: Bool = false,
        folderOn: Bool = false, folderPath: String? = nil
    ) {
        self.cardOn = cardOn; self.photosOn = photosOn; self.photosCanRead = photosCanRead
        self.folderOn = folderOn; self.folderPath = folderPath
    }
}

/// Background worker owning the arrival queue, record, watchers, scans, and lock off the main actor.
public actor ArrivalDraftWorker {
    public struct Timing: Sendable {
        /// Longer than `CardVolumeSource`'s 3 probe attempts (2 × 0.3 s); used ONLY after an explicit switch-on.
        public var switchOnDeviceWait: Duration
        public var cardDebounce: Duration, phoneDebounce: Duration, photosDebounce: Duration
        public var folderDebounce: Duration, folderRestartDelay: Duration
        public var growingRetryDelay: Duration, maxGrowingRetries: Int, settleInterval: Duration
        public var baselineRetryDelay: Duration, slowRetryDelay: Duration

        public init(
            switchOnDeviceWait: Duration = .milliseconds(1200), cardDebounce: Duration = .milliseconds(1500),
            phoneDebounce: Duration = .seconds(2), photosDebounce: Duration = .seconds(3),
            folderDebounce: Duration = .milliseconds(1500), folderRestartDelay: Duration = .milliseconds(500),
            growingRetryDelay: Duration = .seconds(1), maxGrowingRetries: Int = 5,
            settleInterval: Duration = .milliseconds(150), baselineRetryDelay: Duration = .seconds(10),
            slowRetryDelay: Duration = .seconds(30)
        ) {
            self.switchOnDeviceWait = switchOnDeviceWait; self.cardDebounce = cardDebounce
            self.phoneDebounce = phoneDebounce; self.photosDebounce = photosDebounce
            self.folderDebounce = folderDebounce; self.folderRestartDelay = folderRestartDelay
            self.growingRetryDelay = growingRetryDelay; self.maxGrowingRetries = max(1, maxGrowingRetries)
            self.settleInterval = settleInterval; self.baselineRetryDelay = baselineRetryDelay
            self.slowRetryDelay = slowRetryDelay
        }
    }

    public struct Dependencies: Sendable {
        public var store: ArrivalDraftStore
        public var history: any RollHistory
        public var marks: any RollMarks
        public var watcher: any CameraWatching
        public var cardRoll: @Sendable (URL) -> any CameraRoll
        public var photos: PhotoSources
        public var canOpenFile: @Sendable (URL) -> Bool
        public var draftExists: @Sendable (UUID) async -> Bool
        public var createDraft: @Sendable (ArrivalDraftRequest) async throws -> ArrivalCreatedDraft
        public var describeError: @Sendable (any Error, ArrivalSourceKind) -> String
        public var startFolderWatch: @Sendable (URL, [URL]?, @escaping @Sendable () -> Void) -> (@Sendable () -> Void)?
        public var now: @Sendable () -> Date
        public var volumeUUID: @Sendable (URL) -> String?
        public var onEvent: @Sendable (ArrivalWorkerEvent) async -> Void
        public var onGrowingWait: @Sendable (String) -> Void

        public init(
            store: ArrivalDraftStore = .standard, history: any RollHistory = RollHistoryStore.standard,
            marks: any RollMarks = RollMarkStore.standard, watcher: any CameraWatching = CameraHardware.current.watcher,
            cardRoll: @escaping @Sendable (URL) -> any CameraRoll = { VolumeRoll(volume: $0) },
            photos: PhotoSources = CameraHardware.current.photos,
            canOpenFile: @escaping @Sendable (URL) -> Bool = { _ in true },
            draftExists: @escaping @Sendable (UUID) async -> Bool,
            createDraft: @escaping @Sendable (ArrivalDraftRequest) async throws -> ArrivalCreatedDraft,
            describeError: @escaping @Sendable (any Error, ArrivalSourceKind) -> String = { e, _ in e.localizedDescription },
            startFolderWatch: @escaping @Sendable (URL, [URL]?, @escaping @Sendable () -> Void) -> (@Sendable () -> Void)? = { _, _, _ in nil },
            now: @escaping @Sendable () -> Date = { Date() },
            volumeUUID: @escaping @Sendable (URL) -> String? = ArrivalDraftPlanner.defaultVolumeUUID,
            onEvent: @escaping @Sendable (ArrivalWorkerEvent) async -> Void = { _ in },
            onGrowingWait: @escaping @Sendable (String) -> Void = { _ in }
        ) {
            self.store = store; self.history = history; self.marks = marks; self.watcher = watcher
            self.cardRoll = cardRoll; self.photos = photos; self.canOpenFile = canOpenFile
            self.draftExists = draftExists; self.createDraft = createDraft; self.describeError = describeError
            self.startFolderWatch = startFolderWatch; self.now = now; self.volumeUUID = volumeUUID
            self.onEvent = onEvent; self.onGrowingWait = onGrowingWait
        }
    }

    private struct TokenTask { let token: UUID; let task: Task<Void, Never> }

    private let deps: Dependencies
    private let timing: Timing
    private var config = ArrivalSourceConfig()
    private var hasAppliedInitialConfig = false, isPaused = false, isStopped = false

    private var cardWatchTask: Task<Void, Never>?
    private var cardBaselineTasks: [String: TokenTask] = [:]
    private var seenCardKeys: Set<String> = []
    private var cardSeedDeadline: ContinuousClock.Instant?

    private var photosWatchTask: Task<Void, Never>?
    private var phoneWatchTask: Task<Void, Never>?
    private var phoneSeedDeadline: ContinuousClock.Instant?
    private var lastPhoneAvailable = false

    private var folderSetupTask: TokenTask?
    private var stopFolderWatch: (@Sendable () -> Void)?
    private var watchedFolderPath: String?, watchedFolderKey: String?

    private var debounceTasks: [ArrivalWorkerSource: TokenTask] = [:]
    private var growingRetries: [String: Int] = [:]
    private var queue: [ArrivalWorkerSource] = []
    private var activeJob: (id: UUID, source: ArrivalWorkerSource, task: Task<Void, Never>)?
    private var retryAlone = Set<ArrivalWorkerSource>()
    private var activeOthers: [ArrivalWorkerSource] = []
    private var requeueActiveOnCancel = false

    public init(dependencies: Dependencies, timing: Timing = Timing()) { self.deps = dependencies; self.timing = timing }

    public var queuedSources: [ArrivalWorkerSource] { queue }
    public var activeSource: ArrivalWorkerSource? { activeJob?.source }
    public var hasPendingWork: Bool { activeJob != nil || !queue.isEmpty || !debounceTasks.isEmpty }

    public func start() async {
        guard !isStopped else { return }
        let store = deps.store, draftExists = deps.draftExists, now = deps.now()
        _ = try? await store.withPrepareLock { try await store.reconcilePending(draftExists: draftExists, now: now) }
        guard !isStopped else { return }
        await deps.onEvent(.problems(store.snapshot().activeProblems))
    }

    /// Permanently stops this worker. Late calls are ignored so stop always wins.
    public func stop() {
        isStopped = true; requeueActiveOnCancel = false
        cardWatchTask?.cancel(); cardWatchTask = nil
        cardBaselineTasks.values.forEach { $0.task.cancel() }; cardBaselineTasks = [:]
        seenCardKeys = []; cardSeedDeadline = nil
        photosWatchTask?.cancel(); photosWatchTask = nil
        phoneWatchTask?.cancel(); phoneWatchTask = nil; phoneSeedDeadline = nil
        folderSetupTask?.task.cancel(); folderSetupTask = nil
        stopFolderWatch?(); stopFolderWatch = nil
        watchedFolderPath = nil; watchedFolderKey = nil
        debounceTasks.values.forEach { $0.task.cancel() }; debounceTasks = [:]
        growingRetries = [:]; queue = []
        activeJob?.task.cancel(); activeJob = nil
    }

    public func apply(_ next: ArrivalSourceConfig) {
        guard !isStopped else { return }
        let isStartup = !hasAppliedInitialConfig
        hasAppliedInitialConfig = true
        let prev = config
        config = next

        if prev.cardOn != next.cardOn { reconcileCards(enabled: next.cardOn, freshSwitchOn: !isStartup && next.cardOn) }
        if prev.photosOn && !next.photosOn {
            try? deps.store.clearStartingPoint(for: .photos)
            try? deps.store.clearStartingPoint(for: .iphone)
        }
        if (prev.photosOn && prev.photosCanRead) != (next.photosOn && next.photosCanRead) {
            reconcilePhotos(enabled: next.photosOn && next.photosCanRead, freshSwitchOn: !isStartup && !prev.photosOn && next.photosOn)
        }
        if prev.photosOn != next.photosOn { reconcilePhone(enabled: next.photosOn, freshSwitchOn: !isStartup && next.photosOn) }
        if prev.folderOn != next.folderOn || prev.folderPath != next.folderPath {
            if !isStartup, prev.folderOn, let oldKey = watchedFolderKey {
                try? deps.store.clearStartingPoint(for: .folder, key: oldKey)
            }
            reconcileFolder(enabled: next.folderOn, rawPath: next.folderPath, freshSwitchOn: !isStartup)
        }
    }

    public func setPaused(_ paused: Bool) {
        guard !isStopped, isPaused != paused else { return }
        isPaused = paused
        if paused {
            if let active = activeJob { requeueActiveOnCancel = true; active.task.cancel() }
        } else {
            kickQueue()
        }
    }

    public func enqueue(_ source: ArrivalWorkerSource) {
        guard !isStopped, isSourceEnabled(source), !queue.contains(source) else { return }
        queue.append(source)
        kickQueue()
    }

    public func scheduleArrival(_ source: ArrivalWorkerSource, delay: Duration) {
        guard !isStopped, isSourceEnabled(source) else { return }
        debounceTasks[source]?.task.cancel()
        let token = UUID()
        debounceTasks[source] = TokenTask(token: token, task: Task(priority: .utility) { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            await self?.debounceFired(source, token: token)
        })
    }

    public func waitUntilIdle() async {
        while activeJob != nil || (!isPaused && !queue.isEmpty) {
            if let task = activeJob?.task { await task.value } else { await Task.yield() }
        }
    }

    // MARK: - Watchers & starting points

    private func reconcileCards(enabled: Bool, freshSwitchOn: Bool) {
        guard enabled else {
            cardWatchTask?.cancel(); cardWatchTask = nil
            cardBaselineTasks.values.forEach { $0.task.cancel() }; cardBaselineTasks = [:]
            seenCardKeys = []; cardSeedDeadline = nil
            cancelWork { $0.kind == .card }
            return
        }
        guard cardWatchTask == nil else { return }
        seenCardKeys = []
        cardSeedDeadline = freshSwitchOn ? ContinuousClock.now + timing.switchOnDeviceWait : nil
        let watcher = deps.watcher
        cardWatchTask = Task(priority: .utility) { [weak self] in
            for await list in watcher.presences() {
                guard !Task.isCancelled else { return }
                await self?.handleCardPresences(list)
            }
        }
    }

    private func handleCardPresences(_ list: [CameraPresence]) {
        guard config.cardOn, !isStopped else { return }
        let inSwitchOnWait = cardSeedDeadline.map { ContinuousClock.now < $0 } ?? false
        var currentKeys: Set<String> = []
        for volume in list.flatMap(\.link.storageVolumes) {
            let key = ArrivalDraftPlanner.cardSourceKey(for: volume, volumeUUID: deps.volumeUUID)
            currentKeys.insert(key)
            guard seenCardKeys.insert(key).inserted else { continue }
            if inSwitchOnWait { seedCardBaseline(volume: volume, sourceKey: key) }
            else { scheduleArrival(.card(volume), delay: timing.cardDebounce) }
        }
        seenCardKeys = currentKeys
    }

    private func seedCardBaseline(volume: URL, sourceKey: String) {
        cardBaselineTasks[sourceKey]?.task.cancel()
        let token = UUID(), deps = deps, slow = timing.slowRetryDelay
        cardBaselineTasks[sourceKey] = TokenTask(token: token, task: Task(priority: .utility) { [weak self] in
            while !Task.isCancelled && !ArrivalDraftPlanner.looksLikeDroneCard(volume) {
                do {
                    let roll = deps.cardRoll(volume), now = deps.now()
                    try await deps.store.withPrepareLock {
                        try Task.checkCancellation()
                        let passed = try await ArrivalDraftRunner.listAll(from: roll).map { ($0.id, $0.taken.milliseconds) }
                        try deps.store.markCardSeen(sourceKey, passedOver: passed, now: now)
                    }
                    try? deps.store.clearSourceFailure(sourceKey: sourceKey)
                    await deps.onEvent(.problems(deps.store.snapshot().activeProblems))
                    break
                } catch {
                    if ArrivalDraftRunner.isCancellation(error) { break }
                    let delay = await self?.recordStartupFailure(error, source: .card, sourceKey: sourceKey) ?? slow
                    try? await Task.sleep(for: delay)
                }
            }
            await self?.clearCardBaselineTask(sourceKey, token: token)
        })
    }

    private func clearCardBaselineTask(_ key: String, token: UUID) {
        if cardBaselineTasks[key]?.token == token { cardBaselineTasks.removeValue(forKey: key) }
    }

    private func reconcilePhotos(enabled: Bool, freshSwitchOn: Bool) {
        guard enabled else {
            photosWatchTask?.cancel(); photosWatchTask = nil
            cancelWork { $0.kind == .photos }; return
        }
        guard photosWatchTask == nil else { return }
        let deps = deps, timing = timing
        let hadStartingPoint = !freshSwitchOn && deps.store.photoSince("photos") != nil
        photosWatchTask = Task(priority: .utility) { [weak self] in
            if hadStartingPoint {
                await self?.scheduleArrival(.photos, delay: timing.folderRestartDelay)
            } else {
                guard await self?.persistPhotoSince("photos", source: .photos, overwrite: freshSwitchOn) == true else { return }
            }
            for await _ in deps.photos.photosChanges() {
                guard !Task.isCancelled else { return }
                await self?.scheduleArrival(.photos, delay: timing.photosDebounce)
            }
        }
    }

    private func reconcilePhone(enabled: Bool, freshSwitchOn: Bool) {
        guard enabled else {
            phoneWatchTask?.cancel(); phoneWatchTask = nil; phoneSeedDeadline = nil; lastPhoneAvailable = false
            cancelWork { $0.kind == .iphone }; return
        }
        guard phoneWatchTask == nil else { return }
        let deps = deps
        let hadStartingPoint = !freshSwitchOn && deps.store.photoSince("iphone") != nil
        phoneWatchTask = Task(priority: .utility) { [weak self] in
            if !hadStartingPoint {
                guard await self?.persistPhotoSince("iphone", source: .iphone, overwrite: freshSwitchOn) == true else { return }
            }
            await self?.setPhoneSwitchOnWait(!hadStartingPoint)
            for await available in deps.photos.phoneConnections() {
                guard !Task.isCancelled else { return }
                await self?.handlePhoneConnection(available)
            }
        }
    }

    private func persistPhotoSince(_ key: String, source: ArrivalSourceKind, overwrite: Bool) async -> Bool {
        while !Task.isCancelled && !isStopped {
            do {
                _ = try deps.store.setPhotoSince(key, date: deps.now(), overwrite: overwrite)
                try? deps.store.clearSourceFailure(sourceKey: key)
                await deps.onEvent(.problems(deps.store.snapshot().activeProblems))
                return true
            } catch {
                if ArrivalDraftRunner.isCancellation(error) { return false }
                try? await Task.sleep(for: await recordStartupFailure(error, source: source, sourceKey: key))
            }
        }
        return false
    }

    private func setPhoneSwitchOnWait(_ enabled: Bool) {
        phoneSeedDeadline = enabled ? ContinuousClock.now + timing.switchOnDeviceWait : nil
        lastPhoneAvailable = false
    }

    private func handlePhoneConnection(_ available: Bool) {
        guard config.photosOn, !isStopped else { return }
        if let deadline = phoneSeedDeadline, ContinuousClock.now < deadline { lastPhoneAvailable = available; return }
        let justConnected = available && !lastPhoneAvailable
        lastPhoneAvailable = available
        if justConnected { scheduleArrival(.iphone, delay: timing.phoneDebounce) }
    }

    private func reconcileFolder(enabled: Bool, rawPath: String?, freshSwitchOn: Bool) {
        let trimmed = rawPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard enabled, !trimmed.isEmpty else { teardownFolder(); return }
        let folderURL = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        if !freshSwitchOn, watchedFolderPath == folderURL.path, stopFolderWatch != nil || folderSetupTask != nil { return }
        teardownFolder()
        watchedFolderPath = folderURL.path
        watchedFolderKey = ArrivalDraftPlanner.folderSourceKey(for: folderURL)
        let token = UUID()
        folderSetupTask = TokenTask(token: token, task: Task(priority: .utility) { [weak self] in
            await self?.setupWatchedFolder(folderURL, token: token, freshSwitchOn: freshSwitchOn)
        })
    }

    private func teardownFolder() {
        folderSetupTask?.task.cancel(); folderSetupTask = nil
        stopFolderWatch?(); stopFolderWatch = nil
        watchedFolderPath = nil; watchedFolderKey = nil
        cancelWork { $0.kind == .folder }
    }

    private func setupWatchedFolder(_ folderURL: URL, token: UUID, freshSwitchOn: Bool) async {
        defer { if folderSetupTask?.token == token { folderSetupTask = nil } }
        while !Task.isCancelled, !isStopped, config.folderOn, watchedFolderPath == folderURL.path,
              folderSetupTask?.token == token {
            let folderError: CameraError?
            if let info = FileStatIdentity.stat(at: folderURL) {
                if (info.mode & S_IFMT) == S_IFLNK { folderError = .card("Symbolic links are not supported as a watched folder.") }
                else if (info.mode & S_IFMT) != S_IFDIR { folderError = .card("‘\(folderURL.lastPathComponent)’ is not a folder.") }
                else { folderError = nil }
            } else {
                folderError = .card("‘\(folderURL.lastPathComponent)’ could not be found.")
            }
            if let folderError {
                try? await Task.sleep(for: await recordStartupFailure(folderError, source: .folder, sourceKey: "folder:\(folderURL.path)"))
                continue
            }

            let sourceKey = ArrivalDraftPlanner.folderSourceKey(for: folderURL)
            watchedFolderKey = sourceKey
            let needsBaseline = freshSwitchOn || !deps.store.isFolderInitialised(sourceKey)
            var initialKnown: [URL]?
            if needsBaseline {
                do {
                    let store = deps.store, now = deps.now()
                    initialKnown = try await store.withPrepareLock {
                        try Task.checkCancellation()
                        let roll = try await FolderArrivalRoll.scan(folder: folderURL, settleInterval: .zero)
                        try store.markFolderInitialised(sourceKey, seenItems: roll.allItemFingerprints, now: now)
                        return roll.settledFiles
                    }
                } catch {
                    if ArrivalDraftRunner.isCancellation(error) { return }
                    try? await Task.sleep(for: await recordStartupFailure(error, source: .folder, sourceKey: sourceKey))
                    continue
                }
            }

            guard !Task.isCancelled, !isStopped, config.folderOn, watchedFolderPath == folderURL.path,
                  folderSetupTask?.token == token else { return }
            guard let stopHandle = deps.startFolderWatch(folderURL, initialKnown, { [weak self] in
                Task { await self?.folderChanged(folderURL) }
            }) else {
                let err = CameraError.card("Could not watch ‘\(folderURL.lastPathComponent)’.")
                try? await Task.sleep(for: await recordStartupFailure(err, source: .folder, sourceKey: sourceKey))
                continue
            }
            stopFolderWatch?()
            stopFolderWatch = stopHandle
            try? deps.store.clearSourceFailure(sourceKey: sourceKey)
            try? deps.store.clearSourceFailure(sourceKey: "folder:\(folderURL.path)")
            await deps.onEvent(.problems(deps.store.snapshot().activeProblems))
            if !needsBaseline { scheduleArrival(.folder(folderURL), delay: timing.folderRestartDelay) }
            return
        }
    }

    private func folderChanged(_ folderURL: URL) {
        growingRetries.removeValue(forKey: ArrivalDraftPlanner.folderSourceKey(for: folderURL))
        scheduleArrival(.folder(folderURL), delay: timing.folderDebounce)
    }

    private func recordStartupFailure(_ error: any Error, source: ArrivalSourceKind, sourceKey: String) async -> Duration {
        let reason = deps.describeError(error, source)
        let recorded = try? deps.store.recordSourceFailure(source: source, sourceKey: sourceKey, reason: reason, now: deps.now())
        await deps.onEvent(.problems(deps.store.snapshot().activeProblems))
        if recorded?.shouldNotify == true { await deps.onEvent(.problem(sourceTitle: source.title, reason: reason)) }
        let count = recorded?.failure.consecutiveFailures ?? ArrivalDraftStore.failureNoticeThreshold
        return count >= ArrivalDraftStore.failureNoticeThreshold ? timing.slowRetryDelay : timing.baselineRetryDelay
    }

    // MARK: - Queue & single cancellable job

    private func debounceFired(_ source: ArrivalWorkerSource, token: UUID) {
        guard debounceTasks[source]?.token == token else { return }
        debounceTasks.removeValue(forKey: source)
        enqueue(source)
    }

    private func isSourceEnabled(_ source: ArrivalWorkerSource) -> Bool {
        switch source {
        case .card: config.cardOn
        case .iphone: config.photosOn
        case .photos: config.photosOn && config.photosCanRead
        case .folder(let url): config.folderOn && watchedFolderPath == url.standardizedFileURL.path
        }
    }

    private func cancelWork(matching predicate: (ArrivalWorkerSource) -> Bool) {
        for (source, entry) in debounceTasks where predicate(source) { entry.task.cancel(); debounceTasks.removeValue(forKey: source) }
        queue.removeAll(where: predicate)
        if activeOthers.contains(where: predicate) { requeueActiveOnCancel = true; activeJob?.task.cancel() }
        if let active = activeJob, predicate(active.source) { requeueActiveOnCancel = false; active.task.cancel() }
    }

    private func kickQueue() {
        guard !isStopped, !isPaused, activeJob == nil, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        guard isSourceEnabled(next) else { kickQueue(); return }
        // Include sources still settling in the same arrival window. Keep their own
        // events queued so a disconnect or a later file always gets another scan.
        activeOthers = retryAlone.remove(next) == nil
            ? (queue + Array(debounceTasks.keys)).filter { $0 != next && isSourceEnabled($0) }
            : []
        let jobID = UUID()
        requeueActiveOnCancel = false
        activeJob = (id: jobID, source: next, task: Task(priority: .utility) { [weak self] in
            await self?.runJob(id: jobID, source: next)
        })
    }

    private enum JobOutcome: Sendable {
        case created(ArrivalCreatedDraft, sourceKey: String)
        case growing(sourceKey: String, exhausted: Bool)
        case failed(reason: String, notify: Bool)
        case cancelled
        case nothing(sourceKey: String)
    }

    private func runJob(id: UUID, source: ArrivalWorkerSource) async {
        let key = Self.sourceKey(for: source, volumeUUID: deps.volumeUUID)
        let outcome = await Self.execute(source, others: activeOthers, sourceKey: key, retriesSoFar: growingRetries[key] ?? 0, deps: deps, timing: timing)
        await finishJob(id: id, source: source, outcome: outcome)
    }

    private nonisolated static func sourceKey(for source: ArrivalWorkerSource, volumeUUID: @Sendable (URL) -> String?) -> String {
        switch source {
        case .card(let volume): ArrivalDraftPlanner.cardSourceKey(for: volume, volumeUUID: volumeUUID)
        case .iphone: "iphone"
        case .photos: "photos"
        case .folder(let folderURL): ArrivalDraftPlanner.folderSourceKey(for: folderURL)
        }
    }

    private nonisolated static func input(_ source: ArrivalWorkerSource, deps: Dependencies, timing: Timing) -> ArrivalInput? {
        let sourceKey = Self.sourceKey(for: source, volumeUUID: deps.volumeUUID)
        let sinceDate: Date?, makeRoll: @Sendable () async throws -> ArrivalRollScan
        switch source {
        case .card(let volume):
            guard !ArrivalDraftPlanner.looksLikeDroneCard(volume) else { return nil }
            sinceDate = nil; makeRoll = { ArrivalRollScan(roll: deps.cardRoll(volume)) }
        case .iphone:
            guard let saved = deps.store.photoSince("iphone") else { return nil }
            sinceDate = saved; makeRoll = { ArrivalRollScan(roll: deps.photos.iPhone()) }
        case .photos:
            guard deps.photos.access().canRead, let saved = deps.store.photoSince("photos") else { return nil }
            sinceDate = saved; makeRoll = { ArrivalRollScan(roll: deps.photos.photos(.init(limit: 500, sinceDate: saved))) }
        case .folder(let folderURL):
            guard deps.store.isFolderInitialised(sourceKey) else { return nil }
            sinceDate = nil
            makeRoll = {
                let roll = try await FolderArrivalRoll.scan(folder: folderURL, settleInterval: timing.settleInterval)
                return ArrivalRollScan(roll: roll, growingCount: roll.growingFiles.count)
            }
        }

        return ArrivalInput(kind: source.kind, key: sourceKey, since: sinceDate, scan: makeRoll)
    }

    private nonisolated static func execute(
        _ source: ArrivalWorkerSource, others: [ArrivalWorkerSource], sourceKey: String, retriesSoFar: Int, deps: Dependencies, timing: Timing
    ) async -> JobOutcome {
        guard let first = input(source, deps: deps, timing: timing) else { return .nothing(sourceKey: sourceKey) }
        let additional = others.compactMap { input($0, deps: deps, timing: timing) }
        let now = deps.now()
        let ignoreGrowing = retriesSoFar >= timing.maxGrowingRetries
        let wasNotified = deps.store.snapshot().sourceFailures[sourceKey]?.reportedNotice ?? false
        do {
            let result = try await ArrivalDraftRunner.prepare(
                source: source.kind, sourceKey: sourceKey, store: deps.store, history: deps.history, marks: deps.marks,
                sinceDate: first.since, ignoreGrowing: ignoreGrowing, dryRun: false, now: now,
                canOpenFile: deps.canOpenFile, describeError: { deps.describeError($0, source.kind) },
                wholeShoot: true, additional: additional, makeRoll: first.scan, draftExists: deps.draftExists, createDraft: deps.createDraft
            )
            if let draft = result.draft, result.created { return .created(draft, sourceKey: sourceKey) }
            if result.plan.reason == .growing { return .growing(sourceKey: sourceKey, exhausted: ignoreGrowing) }
            return .nothing(sourceKey: sourceKey)
        } catch {
            if ArrivalDraftRunner.isCancellation(error) { return .cancelled }
            let failure = deps.store.snapshot().sourceFailures[sourceKey]
            return .failed(
                reason: failure?.lastReason ?? deps.describeError(error, source.kind),
                notify: (failure?.reportedNotice ?? false) && !wasNotified
            )
        }
    }

    private func finishJob(id: UUID, source: ArrivalWorkerSource, outcome: JobOutcome) async {
        guard activeJob?.id == id else { return }
        if case .failed = outcome, !activeOthers.isEmpty, !isStopped, isSourceEnabled(source) {
            // A locked phone must not strand a readable card until its next insertion.
            retryAlone.insert(source)
            queue.removeAll { $0 == source }
            queue.insert(source, at: 0)
        }
        activeOthers = []
        let shouldRequeue = requeueActiveOnCancel
        requeueActiveOnCancel = false; activeJob = nil

        switch outcome {
        case .cancelled:
            if shouldRequeue, !isStopped, isSourceEnabled(source) {
                queue.removeAll { $0 == source }; queue.insert(source, at: 0)
            }
        case .growing(let key, let exhausted):
            if exhausted { growingRetries.removeValue(forKey: key) } else {
                growingRetries[key] = (growingRetries[key] ?? 0) + 1
                deps.onGrowingWait(key)
                scheduleArrival(source, delay: timing.growingRetryDelay)
            }
            await deps.onEvent(.problems(deps.store.snapshot().activeProblems))
        case .created(let draft, let key):
            growingRetries.removeValue(forKey: key)
            await deps.onEvent(.problems(deps.store.snapshot().activeProblems))
            await deps.onEvent(.created(draft))
        case .failed(let reason, let notify):
            await deps.onEvent(.problems(deps.store.snapshot().activeProblems))
            if notify { await deps.onEvent(.problem(sourceTitle: source.kind.title, reason: reason)) }
        case .nothing(let key):
            growingRetries.removeValue(forKey: key)
            await deps.onEvent(.problems(deps.store.snapshot().activeProblems))
        }
        kickQueue()
    }
}
