import Foundation
import LuttySettings
import os

// MARK: - Public Analysis Types

public enum AnalysisPriority: Int, Comparable, Codable, Sendable {
    case background = 0
    case selection = 1
    case interactive = 2

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct AnalysisProgress: Equatable, Sendable {
    public let fraction: Double?
    public let stage: String
    public let detail: String?

    public init(fraction: Double? = nil, stage: String, detail: String? = nil) {
        self.fraction = fraction
        self.stage = stage
        self.detail = detail
    }
}

public enum AnalysisPauseReason: String, Equatable, Sendable {
    case lowPowerMode = "Low Power Mode"
    case thermalSerious = "Mac is warm"
    case thermalCritical = "Waiting for Mac to cool"
    case memoryPressure = "Low memory"
    case playbackActive = "playing"
    case userPaused = "Paused"

    public var statusLine: String {
        switch self {
        case .userPaused: rawValue
        default: "Paused · \(rawValue)"
        }
    }

    package var pauseReason: AnalysisScheduler.PauseReason {
        AnalysisScheduler.PauseReason(analysisPauseReason: self)
    }
}

// MARK: - Scheduler Package Types

package struct AnalysisJobRequest: Sendable {
    package let id: UUID
    package let cacheKey: AnalysisCacheKey
    package let title: String
    package let featureID: String
    package let sourceURL: URL
    package let modelID: String?
    package let weightClass: ModelWeightClass
    package var priority: AnalysisPriority
    package let showInJobsTrayAfter: Duration

    package init(
        id: UUID = UUID(),
        cacheKey: AnalysisCacheKey,
        title: String,
        featureID: String,
        sourceURL: URL,
        modelID: String? = nil,
        weightClass: ModelWeightClass,
        priority: AnalysisPriority = .background,
        showInJobsTrayAfter: Duration = .milliseconds(500)
    ) {
        self.id = id
        self.cacheKey = cacheKey
        self.title = title
        self.featureID = featureID
        self.sourceURL = sourceURL
        self.modelID = modelID
        self.weightClass = weightClass
        self.priority = priority
        self.showInJobsTrayAfter = showInJobsTrayAfter
    }
}

package enum AnalysisJobEvent: Equatable, Sendable {
    case queued
    case started
    case progress(AnalysisProgress)
    case paused(AnalysisPauseReason)
    case resumed
    case completed
    case failed(String)
    case cancelled
}

package struct AnalysisJobSnapshot: Equatable, Sendable {
    package enum State: Equatable, Sendable {
        case queued
        case running
        case paused(AnalysisPauseReason)
    }

    package let id: UUID
    package let digest: String
    package let title: String
    package let featureID: String
    package let sourceURL: URL
    package let modelID: String?
    package let weightClass: ModelWeightClass
    package let priority: AnalysisPriority
    package let state: State
    package let progress: AnalysisProgress?
    package let subscriberCount: Int
    package let overridePause: Bool
    package let showInJobsTrayAfter: Duration

    /// Structured high-level pause reason for Jobs UI and CLI (`UX-208`).
    package var pauseReason: AnalysisScheduler.PauseReason? {
        guard case .paused(let reason) = state else { return nil }
        return reason.pauseReason
    }
}

package struct AnalysisJobContext: Sendable {
    private let progressHandler: @Sendable (AnalysisProgress) -> Void
    private let checkpointHandler: @Sendable () async throws -> Void

    package init(
        onProgress: @escaping @Sendable (AnalysisProgress) -> Void,
        onCheckpoint: @escaping @Sendable () async throws -> Void
    ) {
        self.progressHandler = onProgress
        self.checkpointHandler = onCheckpoint
    }

    package func reportProgress(_ progress: AnalysisProgress) {
        progressHandler(progress)
    }

    package func checkpoint() async throws {
        try await checkpointHandler()
    }
}

package struct SystemResourceState: Equatable, Sendable {
    package var isLowPowerModeEnabled: Bool
    package var thermalState: ProcessInfo.ThermalState
    package var memoryPressureCritical: Bool
    package var isPlaybackActive: Bool

    package init(
        isLowPowerModeEnabled: Bool = false,
        thermalState: ProcessInfo.ThermalState = .nominal,
        memoryPressureCritical: Bool = false,
        isPlaybackActive: Bool = false
    ) {
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.thermalState = thermalState
        self.memoryPressureCritical = memoryPressureCritical
        self.isPlaybackActive = isPlaybackActive
    }

    package static func current(
        memoryPressureCritical: Bool = false,
        isPlaybackActive: Bool = false
    ) -> SystemResourceState {
        let info = ProcessInfo.processInfo
        return SystemResourceState(
            isLowPowerModeEnabled: info.isLowPowerModeEnabled,
            thermalState: info.thermalState,
            memoryPressureCritical: memoryPressureCritical,
            isPlaybackActive: isPlaybackActive
        )
    }
}

/// Observes macOS Low Power Mode and thermal state notifications and forwards changes safely.
package final class SystemResourceMonitor: @unchecked Sendable {
    private struct ObserverToken: @unchecked Sendable {
        let raw: any NSObjectProtocol
    }

    private let center: NotificationCenter
    private let observers = OSAllocatedUnfairLock<[ObserverToken]>(initialState: [])

    package init(
        notificationCenter: NotificationCenter = .default,
        onChange: @escaping @Sendable () -> Void
    ) {
        self.center = notificationCenter
        start(onChange: onChange)
    }

    internal init(notificationCenter: NotificationCenter = .default) {
        self.center = notificationCenter
    }

    internal func start(onChange: @escaping @Sendable () -> Void) {
        let powerToken = ObserverToken(raw: center.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: nil
        ) { _ in
            onChange()
        })
        let thermalToken = ObserverToken(raw: center.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: nil
        ) { _ in
            onChange()
        })
        let previous = observers.withLock { list -> [ObserverToken] in
            let old = list
            list = [powerToken, thermalToken]
            return old
        }
        for token in previous {
            center.removeObserver(token.raw)
        }
    }

    package func stop() {
        let tokens: [ObserverToken] = observers.withLock { list in
            let current = list
            list.removeAll()
            return current
        }
        for token in tokens {
            center.removeObserver(token.raw)
        }
    }

    deinit {
        stop()
    }
}

// MARK: - AnalysisScheduler Error

package enum AnalysisSchedulerError: Error, LocalizedError, Sendable {
    case coalescedTypeMismatch(digest: String, expected: String, actual: String)

    package var errorDescription: String? {
        switch self {
        case .coalescedTypeMismatch(let digest, let expected, let actual):
            "Coalesced analysis job '\(digest)' produced \(actual), expected \(expected)."
        }
    }
}

// MARK: - AnalysisScheduler Actor

/// Coordinates on-device ML analysis jobs with priority scheduling, digest coalescing,
/// host-RAM concurrency caps, power/thermal/memory-pressure checkpoint pauses, and Jobs events.
package actor AnalysisScheduler {
    package static let shared = AnalysisScheduler()

    /// Structured pause reasons surfaced in Background Jobs rows, group headers, and CLI `analysis status` (`UX-208`).
    package enum PauseReason: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
        case lowPowerMode = "low-power-mode"
        case thermalState = "thermal"
        case memoryPressure = "memory-pressure"
        case playbackActive = "playing"
        case userPaused = "user"

        /// Plain-language cause label (`Low Power Mode`, `Mac is warm`, `Low memory`, `playing`, `Paused`).
        package var label: String {
            switch self {
            case .lowPowerMode: "Low Power Mode"
            case .thermalState: "Mac is warm"
            case .memoryPressure: "Low memory"
            case .playbackActive: "playing"
            case .userPaused: "Paused"
            }
        }

        /// Full status line (`Paused · Low Power Mode`, `Paused · Mac is warm`, `Paused · Low memory`, `Paused · playing`, `Paused`).
        package var statusLine: String {
            switch self {
            case .lowPowerMode: "Paused · Low Power Mode"
            case .thermalState: "Paused · Mac is warm"
            case .memoryPressure: "Paused · Low memory"
            case .playbackActive: "Paused · playing"
            case .userPaused: "Paused"
            }
        }

        /// Canonical CLI slug (`low-power-mode`, `thermal`, `memory-pressure`, `playing`, `user`).
        package var cliSlug: String { rawValue }

        /// True when waiting on a system/playback condition rather than an explicit user pause.
        package var isSystemCondition: Bool { self != .userPaused }

        package init?(cliSlug: String) {
            self.init(rawValue: cliSlug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }

        package init(analysisPauseReason: AnalysisPauseReason) {
            switch analysisPauseReason {
            case .lowPowerMode:
                self = .lowPowerMode
            case .thermalSerious, .thermalCritical:
                self = .thermalState
            case .memoryPressure:
                self = .memoryPressure
            case .playbackActive:
                self = .playbackActive
            case .userPaused:
                self = .userPaused
            }
        }
    }

    /// Snapshot summary for `lutty-cli analysis status` and status-tray indicators (`UX-208`).
    package struct StatusSummary: Codable, Equatable, Sendable {
        package let activeCount: Int
        package let runningCount: Int
        package let queuedCount: Int
        package let pausedCount: Int
        package let pauseReason: PauseReason?
        package let pausedByReason: [String: Int]
        package let isLowPowerModeEnabled: Bool
        package let isPlaybackActive: Bool

        package init(
            activeCount: Int,
            runningCount: Int,
            queuedCount: Int,
            pausedCount: Int,
            pauseReason: PauseReason?,
            pausedByReason: [String: Int],
            isLowPowerModeEnabled: Bool,
            isPlaybackActive: Bool
        ) {
            self.activeCount = activeCount
            self.runningCount = runningCount
            self.queuedCount = queuedCount
            self.pausedCount = pausedCount
            self.pauseReason = pauseReason
            self.pausedByReason = pausedByReason
            self.isLowPowerModeEnabled = isLowPowerModeEnabled
            self.isPlaybackActive = isPlaybackActive
        }
    }

    private final class SubscriberGate: @unchecked Sendable {
        private enum State {
            case pending
            case waiting(CheckedContinuation<any Sendable, any Error>)
            case cancelledBeforeWait
            case resolved(Result<any Sendable, any Error>)
        }

        private let state = OSAllocatedUnfairLock<State>(initialState: .pending)

        func install(_ continuation: CheckedContinuation<any Sendable, any Error>) -> Bool {
            let earlyResult: Result<any Sendable, any Error>? = state.withLock { current in
                switch current {
                case .pending:
                    current = .waiting(continuation)
                    return nil
                case .cancelledBeforeWait:
                    let failure: Result<any Sendable, any Error> = .failure(CancellationError())
                    current = .resolved(failure)
                    return failure
                case .resolved(let result):
                    return result
                case .waiting:
                    return nil
                }
            }
            if let earlyResult {
                continuation.resume(with: earlyResult)
                return false
            }
            return true
        }

        func cancel() {
            let continuation: CheckedContinuation<any Sendable, any Error>? = state.withLock { current in
                switch current {
                case .pending:
                    current = .cancelledBeforeWait
                    return nil
                case .waiting(let cont):
                    current = .resolved(.failure(CancellationError()))
                    return cont
                case .cancelledBeforeWait, .resolved:
                    return nil
                }
            }
            continuation?.resume(throwing: CancellationError())
        }

        var isFinished: Bool {
            state.withLock { current in
                switch current {
                case .cancelledBeforeWait, .resolved: true
                case .pending, .waiting: false
                }
            }
        }

        func resolve(_ result: Result<any Sendable, any Error>) {
            let continuation: CheckedContinuation<any Sendable, any Error>? = state.withLock { current in
                switch current {
                case .waiting(let cont):
                    current = .resolved(result)
                    return cont
                case .pending:
                    current = .resolved(result)
                    return nil
                case .cancelledBeforeWait, .resolved:
                    return nil
                }
            }
            continuation?.resume(with: result)
        }
    }

    private final class CheckpointGate: @unchecked Sendable {
        private enum State {
            case pending
            case waiting(CheckedContinuation<Void, any Error>)
            case cancelledBeforeWait
            case resolved(Result<Void, any Error>)
        }

        private let state = OSAllocatedUnfairLock<State>(initialState: .pending)

        func install(_ continuation: CheckedContinuation<Void, any Error>) -> Bool {
            let earlyResult: Result<Void, any Error>? = state.withLock { current in
                switch current {
                case .pending:
                    current = .waiting(continuation)
                    return nil
                case .cancelledBeforeWait:
                    let failure: Result<Void, any Error> = .failure(CancellationError())
                    current = .resolved(failure)
                    return failure
                case .resolved(let result):
                    return result
                case .waiting:
                    return nil
                }
            }
            if let earlyResult {
                continuation.resume(with: earlyResult)
                return false
            }
            return true
        }

        func cancel() {
            let continuation: CheckedContinuation<Void, any Error>? = state.withLock { current in
                switch current {
                case .pending:
                    current = .cancelledBeforeWait
                    return nil
                case .waiting(let cont):
                    current = .resolved(.failure(CancellationError()))
                    return cont
                case .cancelledBeforeWait, .resolved:
                    return nil
                }
            }
            continuation?.resume(throwing: CancellationError())
        }

        var isFinished: Bool {
            state.withLock { current in
                switch current {
                case .cancelledBeforeWait, .resolved: true
                case .pending, .waiting: false
                }
            }
        }

        func resume() {
            let continuation: CheckedContinuation<Void, any Error>? = state.withLock { current in
                switch current {
                case .waiting(let cont):
                    current = .resolved(.success(()))
                    return cont
                case .pending:
                    current = .resolved(.success(()))
                    return nil
                case .cancelledBeforeWait, .resolved:
                    return nil
                }
            }
            continuation?.resume()
        }
    }

    private enum JobPhase: Equatable {
        case queued
        case running
        case pausedAtCheckpoint(AnalysisPauseReason)
        case waitingForSlot
    }

    private struct JobEntry {
        let id: UUID
        let digest: String
        let request: AnalysisJobRequest
        var priority: AnalysisPriority
        let enqueueSequence: UInt64
        var boostSequence: UInt64
        let work: @Sendable (AnalysisJobContext) async throws -> any Sendable
        var subscribers: [UUID: SubscriberGate]
        var phase: JobPhase = .queued
        var queuedPauseReason: AnalysisPauseReason?
        var progress: AnalysisProgress?
        var overridePause: Bool = false
        var userPaused: Bool = false
        var workerTask: Task<Void, Never>?
        var checkpointWaiters: [UUID: CheckpointGate] = [:]
    }

    private let cache: AnalysisCache?
    private let isCompactRAM: Bool
    private var pauseOnLowPowerMode: Bool
    private let thermalResumeHysteresis: Duration

    private var resourceState: SystemResourceState
    private var effectiveThermalState: ProcessInfo.ThermalState
    private var thermalResumeTask: Task<Void, Never>?
    private var thermalCooldownToken: UInt64 = 0
    private let resourceMonitor: SystemResourceMonitor?

    private var entries: [String: JobEntry] = [:]
    private var drainingWorkers: [UUID: ModelWeightClass] = [:]
    private var sequenceCounter: UInt64 = 0
    private var primaryEventHandler: (@Sendable (UUID, AnalysisJobEvent) -> Void)?
    private var extraEventHandlers: [UUID: @Sendable (UUID, AnalysisJobEvent) -> Void] = [:]
    private var systemPauseObservers: [UUID: @Sendable (PauseReason?) -> Void] = [:]
    private var lastNotifiedSystemPauseReason: PauseReason?

    package init(
        cache: AnalysisCache? = .shared,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
        pauseOnLowPowerMode: Bool? = nil,
        thermalResumeHysteresis: Duration = .seconds(15),
        initialResourceState: SystemResourceState? = nil,
        observeSystemNotifications: Bool = true
    ) {
        self.cache = cache
        self.isCompactRAM = physicalMemoryBytes <= 8 * 1024 * 1024 * 1024
        self.pauseOnLowPowerMode = pauseOnLowPowerMode
            ?? SettingsStore.shared.bool(for: "models.pauseOnLowPowerMode")
        self.thermalResumeHysteresis = thermalResumeHysteresis
        let initial = initialResourceState ?? SystemResourceState.current()
        self.resourceState = initial
        self.effectiveThermalState = initial.thermalState

        let monitor = observeSystemNotifications ? SystemResourceMonitor() : nil
        self.resourceMonitor = monitor
        if let monitor {
            monitor.start { [weak self] in
                Task {
                    await self?.refreshSystemPowerAndThermalState()
                }
            }
        }
    }

    deinit {
        resourceMonitor?.stop()
        thermalResumeTask?.cancel()
        for entry in entries.values {
            entry.workerTask?.cancel()
            for gate in entry.checkpointWaiters.values {
                gate.cancel()
            }
            for sub in entry.subscribers.values {
                sub.cancel()
            }
        }
    }

    // MARK: - Event Hooks & Inspection

    package func setEventHandler(_ handler: (@Sendable (UUID, AnalysisJobEvent) -> Void)?) {
        primaryEventHandler = handler
    }

    @discardableResult
    package func addEventHandler(
        _ handler: @escaping @Sendable (UUID, AnalysisJobEvent) -> Void
    ) -> UUID {
        let id = UUID()
        extraEventHandlers[id] = handler
        return id
    }

    package func removeEventHandler(_ id: UUID) {
        extraEventHandlers.removeValue(forKey: id)
    }

    /// Subscribes to changes in `currentSystemPauseReason()` regardless of whether any jobs are
    /// currently registered in `entries`, returning the observer handle and current pause reason
    /// atomically on the scheduler actor.
    @discardableResult
    package func addSystemPauseObserver(
        _ handler: @escaping @Sendable (PauseReason?) -> Void
    ) -> (id: UUID, current: PauseReason?) {
        let id = UUID()
        let current = currentSystemPauseReason()
        if systemPauseObservers.isEmpty {
            lastNotifiedSystemPauseReason = current
        }
        systemPauseObservers[id] = handler
        return (id, current)
    }

    package func removeSystemPauseObserver(_ id: UUID) {
        systemPauseObservers.removeValue(forKey: id)
    }

    private func notifySystemPauseObserversIfChanged() {
        let current = currentSystemPauseReason()
        guard current != lastNotifiedSystemPauseReason else { return }
        lastNotifiedSystemPauseReason = current
        for observer in systemPauseObservers.values {
            observer(current)
        }
    }

    package func activeJobs() -> [AnalysisJobSnapshot] {
        entries.values
            .sorted { $0.enqueueSequence < $1.enqueueSequence }
            .map { entry in
                let state: AnalysisJobSnapshot.State
                switch entry.phase {
                case .queued, .waitingForSlot:
                    if let reason = pauseReason(for: entry) {
                        state = .paused(reason)
                    } else {
                        state = .queued
                    }
                case .running:
                    state = .running
                case .pausedAtCheckpoint(let reason):
                    state = .paused(reason)
                }
                return AnalysisJobSnapshot(
                    id: entry.id,
                    digest: entry.digest,
                    title: entry.request.title,
                    featureID: entry.request.featureID,
                    sourceURL: entry.request.sourceURL,
                    modelID: entry.request.modelID,
                    weightClass: entry.request.weightClass,
                    priority: entry.priority,
                    state: state,
                    progress: entry.progress,
                    subscriberCount: entry.subscribers.count,
                    overridePause: entry.overridePause,
                    showInJobsTrayAfter: entry.request.showInJobsTrayAfter
                )
            }
    }

    // MARK: - Submission

    /// Submits a generic analysis job with coalescing by `request.cacheKey.digest` and ref-counted cancellation.
    package func submit<T: Sendable>(
        _ request: AnalysisJobRequest,
        work: @escaping @Sendable (AnalysisJobContext) async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let subscriberID = UUID()
        let gate = SubscriberGate()
        let digest = request.cacheKey.digest
        let erasedWork: @Sendable (AnalysisJobContext) async throws -> any Sendable = { context in
            try await work(context)
        }

        let rawResult: any Sendable = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldRegister = gate.install(continuation)
                guard shouldRegister else { return }
                self.registerSubscriber(
                    subscriberID: subscriberID,
                    gate: gate,
                    request: request,
                    work: erasedWork
                )
            }
        } onCancel: {
            gate.cancel()
            Task {
                await self.cancelSubscriber(digest: digest, subscriberID: subscriberID)
            }
        }

        guard let typed = rawResult as? T else {
            throw AnalysisSchedulerError.coalescedTypeMismatch(
                digest: digest,
                expected: String(describing: T.self),
                actual: String(describing: type(of: rawResult))
            )
        }
        return typed
    }

    /// Short-circuits against `AnalysisCache` before scheduling work; stores the result on completion.
    package func submitCached(
        _ request: AnalysisJobRequest,
        work: @escaping @Sendable (AnalysisJobContext) async throws -> Data
    ) async throws -> Data {
        try Task.checkCancellation()
        let cacheToUse = self.cache
        let cacheKey = request.cacheKey
        let taskPriority: TaskPriority = request.priority == .interactive ? .userInitiated : .utility

        var capturedGeneration: String?
        if let cacheToUse {
            let preCheck: (hit: Data?, generation: String?) = try await Self.runOffActor(priority: taskPriority) {
                if let snapshot = try? cacheToUse.get([cacheKey]) {
                    return (snapshot.hits[cacheKey], snapshot.generation)
                }
                return (nil, try? cacheToUse.generation())
            }
            if let hit = preCheck.hit {
                return hit
            }
            capturedGeneration = preCheck.generation
        }

        let generation = capturedGeneration
        return try await submit(request) { context in
            let data = try await work(context)
            if let cacheToUse, Int64(data.count) <= AnalysisCache.maximumPayloadBytes {
                try? await Self.runOffActor(priority: taskPriority) {
                    try cacheToUse.put(data, for: cacheKey, generation: generation)
                }
            }
            return data
        }
    }

    private nonisolated static func runOffActor<T: Sendable>(
        priority: TaskPriority,
        _ operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let task = Task.detached(priority: priority) {
            try Task.checkCancellation()
            return try operation()
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: - Priority Boost & Manual Overrides

    /// Promotes all queued or paused jobs matching `sourceURL` to `.interactive` and dispatches immediately.
    package func boost(sourceURL: URL) {
        let target = sourceURL.resolvingSymlinksInPath().standardizedFileURL
        let matchingDigests = entries.values
            .filter { $0.request.sourceURL.resolvingSymlinksInPath().standardizedFileURL == target }
            .sorted { $0.enqueueSequence < $1.enqueueSequence }
            .map(\.digest)
        for digest in matchingDigests {
            guard var entry = entries[digest] else { continue }
            let wasInteractive = entry.priority == .interactive
            if entry.priority < .interactive {
                entry.priority = .interactive
            }
            entry.boostSequence = nextSequence()
            entries[digest] = entry
            if !wasInteractive {
                resumeIfUnpaused(digest: digest)
            }
        }
        scheduleNext()
    }

    /// Cancels a queued, running, or paused job by its ID, cancelling all subscribers,
    /// its worker task, and any parked checkpoint waiters.
    package func cancel(jobID: UUID) {
        guard let digest = entries.values.first(where: { $0.id == jobID })?.digest,
              let entry = entries.removeValue(forKey: digest) else {
            return
        }
        if entry.phase == .running {
            drainingWorkers[entry.id] = entry.request.weightClass
        }
        entry.workerTask?.cancel()
        for gate in entry.checkpointWaiters.values {
            gate.cancel()
        }
        for subscriber in entry.subscribers.values {
            subscriber.cancel()
        }
        emit(jobID: entry.id, event: .cancelled)
        scheduleNext()
    }

    /// Pauses a queued, running, or waiting job until `resume(jobID:)` or `runNow(jobID:)` is called.
    /// Running jobs park at their next `AnalysisJobContext.checkpoint()`.
    package func pause(jobID: UUID) {
        guard let digest = entries.values.first(where: { $0.id == jobID })?.digest,
              var entry = entries[digest] else {
            return
        }
        guard !entry.userPaused else { return }
        entry.userPaused = true
        entry.overridePause = false
        switch entry.phase {
        case .queued:
            let previousReason = entry.queuedPauseReason
            entry.queuedPauseReason = .userPaused
            entries[digest] = entry
            if previousReason != .userPaused {
                emit(jobID: entry.id, event: .paused(.userPaused))
            }
        case .waitingForSlot:
            entry.phase = .pausedAtCheckpoint(.userPaused)
            entries[digest] = entry
            emit(jobID: entry.id, event: .paused(.userPaused))
        case .pausedAtCheckpoint(let existingReason):
            entry.phase = .pausedAtCheckpoint(.userPaused)
            entries[digest] = entry
            if existingReason != .userPaused {
                emit(jobID: entry.id, event: .paused(.userPaused))
            }
        case .running:
            entries[digest] = entry
        }
    }

    /// Resumes a user-paused job. If a system hold (thermal, Low Power Mode, playback) is active,
    /// the job waits on that system condition until it clears or `runNow(jobID:)` is called.
    package func resume(jobID: UUID) {
        guard let digest = entries.values.first(where: { $0.id == jobID })?.digest,
              var entry = entries[digest],
              entry.userPaused else {
            return
        }
        entry.userPaused = false
        entry.boostSequence = nextSequence()
        entries[digest] = entry
        switch entry.phase {
        case .queued, .pausedAtCheckpoint, .waitingForSlot:
            resumeIfUnpaused(digest: digest)
        case .running:
            break
        }
        scheduleNext()
    }

    /// Resumes a paused job immediately despite Low Power Mode, thermal, playback, memory pressure, or user pause holds.
    package func runNow(jobID: UUID) {
        guard let digest = entries.values.first(where: { $0.id == jobID })?.digest else {
            return
        }
        resumeOverride(digest: digest)
    }

    /// Resumes all currently paused jobs (or only those waiting on `reason`) immediately,
    /// overriding thermal, power, playback, memory pressure, and user pauses.
    @discardableResult
    package func runAllPausedNow(reason: PauseReason? = nil) -> [UUID] {
        let matching = entries.values
            .sorted { $0.enqueueSequence < $1.enqueueSequence }
            .compactMap { entry -> (digest: String, id: UUID)? in
                let effectiveReason: AnalysisPauseReason?
                switch entry.phase {
                case .pausedAtCheckpoint(let checkpointReason):
                    effectiveReason = checkpointReason
                case .queued, .waitingForSlot:
                    effectiveReason = pauseReason(for: entry)
                case .running:
                    effectiveReason = entry.userPaused ? .userPaused : nil
                }
                guard let effectiveReason else { return nil }
                if let reason, effectiveReason.pauseReason != reason {
                    return nil
                }
                return (entry.digest, entry.id)
            }
        guard !matching.isEmpty else { return [] }
        for item in matching {
            guard var entry = entries[item.digest] else { continue }
            entry.userPaused = false
            entry.overridePause = true
            entry.boostSequence = nextSequence()
            entries[item.digest] = entry
            resumeIfUnpaused(digest: item.digest)
        }
        scheduleNext()
        return matching.map(\.id)
    }

    /// Resumes a paused job identified by its cache digest immediately.
    package func resumeOverride(digest: String) {
        guard var entry = entries[digest] else { return }
        entry.userPaused = false
        entry.overridePause = true
        entry.boostSequence = nextSequence()
        entries[digest] = entry
        resumeIfUnpaused(digest: digest)
        scheduleNext()
    }

    // MARK: - Resource State Controls

    package func setPauseOnLowPowerMode(_ enabled: Bool) {
        pauseOnLowPowerMode = enabled
        notifySystemPauseObserversIfChanged()
        reevaluatePausedJobs()
        scheduleNext()
    }

    package func setLowPowerMode(_ enabled: Bool) {
        var next = resourceState
        next.isLowPowerModeEnabled = enabled
        updateResourceState(next)
    }

    package func setThermalState(_ state: ProcessInfo.ThermalState) {
        var next = resourceState
        next.thermalState = state
        updateResourceState(next)
    }

    package func setMemoryPressureCritical(_ isCritical: Bool) {
        var next = resourceState
        next.memoryPressureCritical = isCritical
        updateResourceState(next)
    }

    package func setPlaybackActive(_ active: Bool) {
        var next = resourceState
        next.isPlaybackActive = active
        updateResourceState(next)
    }

    /// The highest-precedence system/playback hold currently active on the scheduler, if any.
    package func currentSystemPauseReason() -> PauseReason? {
        if effectiveThermalState == .critical || effectiveThermalState == .serious {
            return .thermalState
        }
        if resourceState.memoryPressureCritical {
            return .memoryPressure
        }
        if pauseOnLowPowerMode && resourceState.isLowPowerModeEnabled {
            return .lowPowerMode
        }
        if resourceState.isPlaybackActive {
            return .playbackActive
        }
        return nil
    }

    /// Structured summary for CLI (`lutty-cli analysis status`) and Jobs badges.
    package func statusSummary() -> StatusSummary {
        let snapshots = activeJobs()
        var runningCount = 0
        var queuedCount = 0
        var pausedCount = 0
        var pausedByReason: [String: Int] = [:]
        var observedReasons: Set<PauseReason> = []

        for job in snapshots {
            switch job.state {
            case .running:
                runningCount += 1
            case .queued:
                queuedCount += 1
            case .paused(let rawReason):
                pausedCount += 1
                let reason = rawReason.pauseReason
                observedReasons.insert(reason)
                pausedByReason[reason.cliSlug, default: 0] += 1
            }
        }

        let priorityOrder: [PauseReason] = [.thermalState, .memoryPressure, .lowPowerMode, .playbackActive, .userPaused]
        let dominantReason = priorityOrder.first(where: { observedReasons.contains($0) })
            ?? currentSystemPauseReason()

        return StatusSummary(
            activeCount: runningCount + queuedCount,
            runningCount: runningCount,
            queuedCount: queuedCount,
            pausedCount: pausedCount,
            pauseReason: dominantReason,
            pausedByReason: pausedByReason,
            isLowPowerModeEnabled: resourceState.isLowPowerModeEnabled,
            isPlaybackActive: resourceState.isPlaybackActive
        )
    }

    package func updateResourceState(_ newState: SystemResourceState) {
        let previousThermal = resourceState.thermalState
        resourceState = newState
        updateThermalHysteresis(previous: previousThermal, current: newState.thermalState)
        notifySystemPauseObserversIfChanged()
        reevaluatePausedJobs()
        scheduleNext()
    }

    private func refreshSystemPowerAndThermalState() {
        let info = ProcessInfo.processInfo
        var next = resourceState
        next.isLowPowerModeEnabled = info.isLowPowerModeEnabled
        next.thermalState = info.thermalState
        updateResourceState(next)
    }

    private func updateThermalHysteresis(
        previous: ProcessInfo.ThermalState,
        current: ProcessInfo.ThermalState
    ) {
        let currentSeverity = thermalSeverity(current)
        let effectiveSeverity = thermalSeverity(effectiveThermalState)

        if currentSeverity >= effectiveSeverity {
            // Escalating or matching effective severity: apply immediately and invalidate any cool-down timer.
            thermalCooldownToken &+= 1
            thermalResumeTask?.cancel()
            thermalResumeTask = nil
            effectiveThermalState = current
            return
        }

        // Cooling down from `.serious` or `.critical`.
        if effectiveSeverity >= 2 {
            if thermalResumeHysteresis <= .zero {
                thermalCooldownToken &+= 1
                thermalResumeTask?.cancel()
                thermalResumeTask = nil
                effectiveThermalState = current
                return
            }
            // Do not restart an active cool-down timer on unchanged thermal state or safe-state transitions (.nominal <-> .fair).
            if thermalResumeTask != nil {
                if current == previous {
                    return
                }
                if thermalSeverity(previous) < 2 && currentSeverity < 2 {
                    return
                }
            }
            // Wait for hysteresis period before lowering `effectiveThermalState`.
            thermalCooldownToken &+= 1
            let expectedToken = thermalCooldownToken
            thermalResumeTask?.cancel()
            let waitDuration = thermalResumeHysteresis
            thermalResumeTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: waitDuration)
                } catch {
                    return
                }
                await self?.completeThermalCooldown(expectedToken: expectedToken)
            }
        } else {
            effectiveThermalState = current
        }
    }

    private func completeThermalCooldown(expectedToken: UInt64) {
        guard expectedToken == thermalCooldownToken else { return }
        thermalResumeTask = nil
        effectiveThermalState = resourceState.thermalState
        notifySystemPauseObserversIfChanged()
        reevaluatePausedJobs()
        scheduleNext()
    }

    private func thermalSeverity(_ state: ProcessInfo.ThermalState) -> Int {
        switch state {
        case .nominal: 0
        case .fair: 1
        case .serious: 2
        case .critical: 3
        @unknown default: 0
        }
    }

    private func pauseReason(for entry: JobEntry) -> AnalysisPauseReason? {
        pauseReason(
            for: entry.priority,
            overridePause: entry.overridePause,
            userPaused: entry.userPaused
        )
    }

    private func pauseReason(
        for priority: AnalysisPriority,
        overridePause: Bool,
        userPaused: Bool = false
    ) -> AnalysisPauseReason? {
        if userPaused {
            return .userPaused
        }
        if overridePause {
            return nil
        }
        if effectiveThermalState == .critical {
            return .thermalCritical
        }
        if priority < .interactive {
            if effectiveThermalState == .serious {
                return .thermalSerious
            }
            if resourceState.memoryPressureCritical {
                return .memoryPressure
            }
            if pauseOnLowPowerMode && resourceState.isLowPowerModeEnabled {
                return .lowPowerMode
            }
            if resourceState.isPlaybackActive {
                return .playbackActive
            }
        }
        return nil
    }

    private func reevaluatePausedJobs() {
        for digest in Array(entries.keys) {
            resumeIfUnpaused(digest: digest)
        }
    }

    private func resumeIfUnpaused(digest: String) {
        guard var entry = entries[digest] else { return }
        let currentReason = pauseReason(for: entry)
        switch entry.phase {
        case .pausedAtCheckpoint(let existingReason):
            if let currentReason {
                if currentReason != existingReason {
                    entry.phase = .pausedAtCheckpoint(currentReason)
                    entries[digest] = entry
                    emit(jobID: entry.id, event: .paused(currentReason))
                }
                return
            }
            entry.phase = .waitingForSlot
            entries[digest] = entry
        case .waitingForSlot:
            if let currentReason {
                entry.phase = .pausedAtCheckpoint(currentReason)
                entries[digest] = entry
                emit(jobID: entry.id, event: .paused(currentReason))
            }
        case .queued:
            if let currentReason {
                if entry.queuedPauseReason != currentReason {
                    entry.queuedPauseReason = currentReason
                    entries[digest] = entry
                    emit(jobID: entry.id, event: .paused(currentReason))
                }
            } else if entry.queuedPauseReason != nil {
                entry.queuedPauseReason = nil
                entries[digest] = entry
                emit(jobID: entry.id, event: .resumed)
            }
        case .running:
            break
        }
    }

    // MARK: - Coalescing, Queueing & Execution

    private func nextSequence() -> UInt64 {
        sequenceCounter &+= 1
        return sequenceCounter
    }

    private func registerSubscriber(
        subscriberID: UUID,
        gate: SubscriberGate,
        request: AnalysisJobRequest,
        work: @escaping @Sendable (AnalysisJobContext) async throws -> any Sendable
    ) {
        guard !gate.isFinished else { return }
        let digest = request.cacheKey.digest

        if var existing = entries[digest] {
            existing.subscribers[subscriberID] = gate
            let oldPriority = existing.priority
            if request.priority > existing.priority {
                existing.priority = request.priority
            }
            if existing.priority == .interactive {
                existing.boostSequence = nextSequence()
            }
            entries[digest] = existing
            if existing.priority > oldPriority {
                resumeIfUnpaused(digest: digest)
                scheduleNext()
            }
            return
        }

        let seq = nextSequence()
        var entry = JobEntry(
            id: request.id,
            digest: digest,
            request: request,
            priority: request.priority,
            enqueueSequence: seq,
            boostSequence: seq,
            work: work,
            subscribers: [subscriberID: gate]
        )
        let initialPause = pauseReason(for: entry)
        entry.queuedPauseReason = initialPause
        entries[digest] = entry
        emit(jobID: entry.id, event: .queued)
        if let initialPause {
            emit(jobID: entry.id, event: .paused(initialPause))
        }
        scheduleNext()
    }

    private func cancelSubscriber(digest: String, subscriberID: UUID) {
        guard var entry = entries[digest] else { return }
        entry.subscribers.removeValue(forKey: subscriberID)
        if entry.subscribers.isEmpty {
            entries.removeValue(forKey: digest)
            if entry.phase == .running {
                drainingWorkers[entry.id] = entry.request.weightClass
            }
            entry.workerTask?.cancel()
            for gate in entry.checkpointWaiters.values {
                gate.cancel()
            }
            emit(jobID: entry.id, event: .cancelled)
            scheduleNext()
        } else {
            entries[digest] = entry
        }
    }

    private func scheduleNext() {
        while let nextDigest = selectNextRunnableDigest() {
            guard let phase = entries[nextDigest]?.phase else { continue }
            switch phase {
            case .queued:
                startJob(digest: nextDigest)
            case .waitingForSlot:
                resumeCheckpointJob(digest: nextDigest)
            case .running, .pausedAtCheckpoint:
                return
            }
        }
    }

    private func resumeCheckpointJob(digest: String) {
        guard var entry = entries[digest], entry.phase == .waitingForSlot else { return }
        let waiters = Array(entry.checkpointWaiters.values)
        entry.checkpointWaiters.removeAll()
        entry.phase = .running
        entries[digest] = entry
        emit(jobID: entry.id, event: .resumed)
        for gate in waiters {
            gate.resume()
        }
    }

    private func selectNextRunnableDigest() -> String? {
        var runningHeavy = 0
        var runningMedium = 0
        var runningLight = 0

        for entry in entries.values {
            switch entry.phase {
            case .running:
                switch entry.request.weightClass {
                case .heavy: runningHeavy += 1
                case .medium: runningMedium += 1
                case .light: runningLight += 1
                }
            case .queued, .pausedAtCheckpoint, .waitingForSlot:
                break
            }
        }

        for weightClass in drainingWorkers.values {
            switch weightClass {
            case .heavy: runningHeavy += 1
            case .medium: runningMedium += 1
            case .light: runningLight += 1
            }
        }

        let totalRunning = runningHeavy + runningMedium + runningLight
        let candidates = entries.values.filter { entry in
            guard entry.phase == .queued || entry.phase == .waitingForSlot else { return false }
            guard pauseReason(for: entry) == nil else {
                return false
            }
            return canStart(
                weightClass: entry.request.weightClass,
                overridePause: entry.overridePause,
                runningHeavy: runningHeavy,
                runningMedium: runningMedium,
                runningLight: runningLight,
                totalRunning: totalRunning
            )
        }

        return candidates
            .sorted { lhs, rhs in
                if lhs.priority != rhs.priority {
                    return lhs.priority > rhs.priority
                }
                if lhs.priority == .interactive {
                    if lhs.boostSequence != rhs.boostSequence {
                        return lhs.boostSequence > rhs.boostSequence
                    }
                    return lhs.enqueueSequence > rhs.enqueueSequence
                }
                return lhs.enqueueSequence < rhs.enqueueSequence
            }
            .first?
            .digest
    }

    private func canStart(
        weightClass: ModelWeightClass,
        overridePause: Bool,
        runningHeavy: Int,
        runningMedium: Int,
        runningLight: Int,
        totalRunning: Int
    ) -> Bool {
        if effectiveThermalState == .serious && !overridePause {
            // During thermal .serious, interactive runs at max 1 concurrent job total.
            return totalRunning == 0
        }

        if isCompactRAM {
            // <= 8 GiB: .heavy and .medium are mutually exclusive; max 1 .light/.medium.
            switch weightClass {
            case .heavy:
                return runningHeavy == 0 && runningMedium == 0
            case .medium:
                return runningHeavy == 0 && runningMedium == 0 && runningLight == 0
            case .light:
                return (runningLight + runningMedium) < 1
            }
        }

        // > 8 GiB: max 1 .heavy + max 2 .light/.medium.
        switch weightClass {
        case .heavy:
            return runningHeavy < 1
        case .medium, .light:
            return (runningLight + runningMedium) < 2
        }
    }

    private func startJob(digest: String) {
        guard var entry = entries[digest], entry.phase == .queued else { return }
        entry.phase = .running
        entry.queuedPauseReason = nil

        let jobID = entry.id
        let work = entry.work
        let taskPriority: TaskPriority = entry.priority == .interactive ? .userInitiated : .utility

        // Progress that arrives while a delivery is waiting replaces the waiting value.
        let undelivered = OSAllocatedUnfairLock<AnalysisProgress?>(initialState: nil)
        let context = AnalysisJobContext(
            onProgress: { [weak self] progress in
                let isWaiting = undelivered.withLock { latest in
                    defer { latest = progress }
                    return latest != nil
                }
                guard !isWaiting else { return }
                Task {
                    await self?.recordProgress(digest: digest, jobID: jobID, from: undelivered)
                }
            },
            onCheckpoint: { [weak self] in
                guard let self else { throw CancellationError() }
                try await self.performCheckpoint(digest: digest, jobID: jobID)
            }
        )

        let worker = Task.detached(priority: taskPriority) { [weak self] in
            let result: Result<any Sendable, any Error>
            do {
                try Task.checkCancellation()
                let value = try await work(context)
                try Task.checkCancellation()
                result = .success(value)
            } catch {
                result = .failure(error)
            }
            await self?.finishJob(digest: digest, jobID: jobID, result: result)
        }

        entry.workerTask = worker
        entries[digest] = entry
        emit(jobID: jobID, event: .started)
    }

    private func recordProgress(
        digest: String, jobID: UUID, from undelivered: OSAllocatedUnfairLock<AnalysisProgress?>
    ) {
        let latest = undelivered.withLock { latest in
            defer { latest = nil }
            return latest
        }
        guard let progress = latest else { return }
        guard var entry = entries[digest], entry.id == jobID else { return }
        entry.progress = progress
        entries[digest] = entry
        emit(jobID: entry.id, event: .progress(progress))
    }

    private func performCheckpoint(digest: String, jobID: UUID) async throws {
        try Task.checkCancellation()
        guard currentPauseReasonForJob(digest: digest, jobID: jobID) != nil else {
            return
        }

        let waiterID = UUID()
        let gate = CheckpointGate()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldPark = gate.install(continuation)
                guard shouldPark else { return }
                self.parkCheckpointWaiter(
                    digest: digest,
                    jobID: jobID,
                    waiterID: waiterID,
                    gate: gate
                )
            }
        } onCancel: {
            gate.cancel()
            Task {
                await self.removeCheckpointWaiter(digest: digest, jobID: jobID, waiterID: waiterID)
            }
        }
        try Task.checkCancellation()
    }

    private func currentPauseReasonForJob(digest: String, jobID: UUID) -> AnalysisPauseReason? {
        guard let entry = entries[digest], entry.id == jobID else { return nil }
        return pauseReason(for: entry)
    }

    private func parkCheckpointWaiter(
        digest: String,
        jobID: UUID,
        waiterID: UUID,
        gate: CheckpointGate
    ) {
        guard !gate.isFinished else { return }
        guard var entry = entries[digest], entry.id == jobID else {
            gate.cancel()
            return
        }
        guard let reason = pauseReason(for: entry) else {
            gate.resume()
            return
        }
        let previousReason: AnalysisPauseReason?
        if case .pausedAtCheckpoint(let existingReason) = entry.phase {
            previousReason = existingReason
        } else {
            previousReason = nil
        }
        entry.phase = .pausedAtCheckpoint(reason)
        entry.checkpointWaiters[waiterID] = gate
        entries[digest] = entry
        if previousReason == nil {
            emit(jobID: entry.id, event: .paused(reason))
            scheduleNext()
        } else if reason != previousReason {
            emit(jobID: entry.id, event: .paused(reason))
        }
    }

    private func removeCheckpointWaiter(digest: String, jobID: UUID, waiterID: UUID) {
        guard var entry = entries[digest], entry.id == jobID else { return }
        entry.checkpointWaiters.removeValue(forKey: waiterID)
        entries[digest] = entry
    }

    private func finishJob(
        digest: String,
        jobID: UUID,
        result: Result<any Sendable, any Error>
    ) {
        drainingWorkers.removeValue(forKey: jobID)
        guard let entry = entries[digest], entry.id == jobID else {
            scheduleNext()
            return
        }
        entries.removeValue(forKey: digest)

        for gate in entry.checkpointWaiters.values {
            gate.cancel()
        }

        switch result {
        case .success:
            emit(jobID: entry.id, event: .completed)
        case .failure(let error):
            if error is CancellationError {
                emit(jobID: entry.id, event: .cancelled)
            } else {
                emit(jobID: entry.id, event: .failed(error.localizedDescription))
            }
        }

        for subscriber in entry.subscribers.values {
            subscriber.resolve(result)
        }

        scheduleNext()
    }

    private func emit(jobID: UUID, event: AnalysisJobEvent) {
        primaryEventHandler?(jobID, event)
        for handler in extraEventHandlers.values {
            handler(jobID, event)
        }
    }
}
