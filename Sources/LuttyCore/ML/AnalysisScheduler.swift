import Foundation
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

    package init(
        isLowPowerModeEnabled: Bool = false,
        thermalState: ProcessInfo.ThermalState = .nominal,
        memoryPressureCritical: Bool = false
    ) {
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.thermalState = thermalState
        self.memoryPressureCritical = memoryPressureCritical
    }

    package static func current(memoryPressureCritical: Bool = false) -> SystemResourceState {
        let info = ProcessInfo.processInfo
        return SystemResourceState(
            isLowPowerModeEnabled: info.isLowPowerModeEnabled,
            thermalState: info.thermalState,
            memoryPressureCritical: memoryPressureCritical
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
        let powerToken = ObserverToken(raw: notificationCenter.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: nil
        ) { _ in
            onChange()
        })
        let thermalToken = ObserverToken(raw: notificationCenter.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: nil
        ) { _ in
            onChange()
        })
        observers.withLock { list in
            list = [powerToken, thermalToken]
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
        var progress: AnalysisProgress?
        var overridePause: Bool = false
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
    private nonisolated(unsafe) var resourceMonitor: SystemResourceMonitor?

    private var entries: [String: JobEntry] = [:]
    private var drainingWorkers: [UUID: ModelWeightClass] = [:]
    private var sequenceCounter: UInt64 = 0
    private var primaryEventHandler: (@Sendable (UUID, AnalysisJobEvent) -> Void)?
    private var extraEventHandlers: [UUID: @Sendable (UUID, AnalysisJobEvent) -> Void] = [:]

    package init(
        cache: AnalysisCache? = .shared,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
        pauseOnLowPowerMode: Bool = true,
        thermalResumeHysteresis: Duration = .seconds(15),
        initialResourceState: SystemResourceState? = nil,
        observeSystemNotifications: Bool = true
    ) {
        self.cache = cache
        self.isCompactRAM = physicalMemoryBytes <= 8 * 1024 * 1024 * 1024
        self.pauseOnLowPowerMode = pauseOnLowPowerMode
        self.thermalResumeHysteresis = thermalResumeHysteresis
        let initial = initialResourceState ?? SystemResourceState.current()
        self.resourceState = initial
        self.effectiveThermalState = initial.thermalState

        if observeSystemNotifications {
            self.resourceMonitor = SystemResourceMonitor { [weak self] in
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

    package func activeJobs() -> [AnalysisJobSnapshot] {
        entries.values
            .sorted { $0.enqueueSequence < $1.enqueueSequence }
            .map { entry in
                let state: AnalysisJobSnapshot.State
                switch entry.phase {
                case .queued, .waitingForSlot:
                    if let reason = pauseReason(for: entry.priority, overridePause: entry.overridePause) {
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

    /// Resumes a paused job immediately despite Low Power Mode, thermal, or memory pressure limits.
    package func runNow(jobID: UUID) {
        guard let digest = entries.values.first(where: { $0.id == jobID })?.digest else {
            return
        }
        resumeOverride(digest: digest)
    }

    /// Resumes a paused job identified by its cache digest immediately.
    package func resumeOverride(digest: String) {
        guard var entry = entries[digest] else { return }
        entry.overridePause = true
        entry.boostSequence = nextSequence()
        entries[digest] = entry
        resumeIfUnpaused(digest: digest)
        scheduleNext()
    }

    // MARK: - Resource State Controls

    package func setPauseOnLowPowerMode(_ enabled: Bool) {
        pauseOnLowPowerMode = enabled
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

    package func updateResourceState(_ newState: SystemResourceState) {
        let previousThermal = resourceState.thermalState
        resourceState = newState
        updateThermalHysteresis(previous: previousThermal, current: newState.thermalState)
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

    private func pauseReason(
        for priority: AnalysisPriority,
        overridePause: Bool
    ) -> AnalysisPauseReason? {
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
        switch entry.phase {
        case .pausedAtCheckpoint:
            guard pauseReason(for: entry.priority, overridePause: entry.overridePause) == nil else {
                return
            }
            entry.phase = .waitingForSlot
            entries[digest] = entry
        case .waitingForSlot:
            if let reason = pauseReason(for: entry.priority, overridePause: entry.overridePause) {
                entry.phase = .pausedAtCheckpoint(reason)
                entries[digest] = entry
                emit(jobID: entry.id, event: .paused(reason))
            }
        case .queued, .running:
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
        let entry = JobEntry(
            id: request.id,
            digest: digest,
            request: request,
            priority: request.priority,
            enqueueSequence: seq,
            boostSequence: seq,
            work: work,
            subscribers: [subscriberID: gate]
        )
        entries[digest] = entry
        emit(jobID: entry.id, event: .queued)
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
            guard pauseReason(for: entry.priority, overridePause: entry.overridePause) == nil else {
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

        let jobID = entry.id
        let work = entry.work
        let taskPriority: TaskPriority = entry.priority == .interactive ? .userInitiated : .utility

        let context = AnalysisJobContext(
            onProgress: { [weak self] progress in
                Task {
                    await self?.recordProgress(digest: digest, jobID: jobID, progress: progress)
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

    private func recordProgress(digest: String, jobID: UUID, progress: AnalysisProgress) {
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
        return pauseReason(for: entry.priority, overridePause: entry.overridePause)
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
        guard let reason = pauseReason(for: entry.priority, overridePause: entry.overridePause) else {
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
