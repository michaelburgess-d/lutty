import CoreML
import Dispatch
import Foundation
import LuttyFoundation
import LuttySettings
import os

// MARK: - Compute Units & Pressure Types

public enum MemoryPressureLevel: String, Equatable, Sendable {
    case normal
    case warning
    case critical
}

public enum ModelRuntimeError: Error, LocalizedError, Sendable, Equatable {
    case modelNotDownloadable(String)
    case noComponents(String)
    case loadFailed(modelID: String, component: String, attemptedUnits: [String], reason: String)

    public var errorDescription: String? {
        switch self {
        case .modelNotDownloadable(let id):
            "Model '\(id)' is not a downloadable Core ML model."
        case .noComponents(let id):
            "Model '\(id)' has no compiled Core ML components."
        case .loadFailed(let modelID, let component, let attemptedUnits, let reason):
            "Failed to load '\(modelID)' component '\(component)' after trying [\(attemptedUnits.joined(separator: ", "))]: \(reason)"
        }
    }
}

extension ModelComputePreference {
    package var fallbackChain: [MLComputeUnits] {
        switch self {
        case .automatic:
            [.all, .cpuAndGPU, .cpuOnly]
        case .cpuAndNeuralEngine:
            [.cpuAndNeuralEngine, .cpuAndGPU, .cpuOnly]
        case .cpuAndGPU:
            [.cpuAndGPU, .cpuOnly]
        case .cpuOnly:
            [.cpuOnly]
        }
    }
}

extension MLComputeUnits {
    package var diagnosticLabel: String {
        switch self {
        case .all: "all"
        case .cpuAndNeuralEngine: "cpuAndNeuralEngine"
        case .cpuAndGPU: "cpuAndGPU"
        case .cpuOnly: "cpuOnly"
        @unknown default: "unknown(\(rawValue))"
        }
    }
}

// MARK: - Synchronous Lease Registry

/// Lock-backed registry of active model leases keyed by `(modelID, version, directoryName)`.
///
/// Decouples `ModelStore` from `ModelRuntime` so `ModelStore.shared` and `ModelRuntime.shared`
/// have zero static-initialization circularity and `ModelStore.withStoreLock` can query leases
/// synchronously without actor re-entrancy or deadlock risk.
package final class ModelLeaseRegistry: Sendable {
    package struct Key: Hashable, Sendable {
        package let modelID: String
        package let version: String
        package let directoryName: String

        package init(modelID: String, version: String, directoryName: String) {
            self.modelID = modelID
            self.version = version
            self.directoryName = directoryName
        }
    }

    package static let shared = ModelLeaseRegistry()

    private let counts = OSAllocatedUnfairLock(initialState: [Key: Int]())

    package init() {}

    package static func defaultHasActiveLease(
        id: String,
        version: String?,
        directoryName: String?
    ) -> Bool {
        shared.hasActiveLease(id: id, version: version, directoryName: directoryName)
    }

    package func acquire(modelID: String, version: String, directoryName: String, count: Int = 1) {
        guard count > 0 else { return }
        let key = Key(modelID: modelID, version: version, directoryName: directoryName)
        counts.withLock { table in
            table[key, default: 0] += count
        }
    }

    @discardableResult
    package func release(modelID: String, version: String, directoryName: String, count: Int = 1) -> Int {
        guard count > 0 else { return activeLeaseCount(id: modelID, version: version, directoryName: directoryName) }
        let key = Key(modelID: modelID, version: version, directoryName: directoryName)
        return counts.withLock { table in
            let current = table[key, default: 0]
            let next = max(0, current - count)
            if next == 0 {
                table.removeValue(forKey: key)
            } else {
                table[key] = next
            }
            return next
        }
    }

    package func hasActiveLease(
        id: String,
        version: String? = nil,
        directoryName: String? = nil
    ) -> Bool {
        activeLeaseCount(id: id, version: version, directoryName: directoryName) > 0
    }

    package func activeLeaseCount(
        id: String,
        version: String? = nil,
        directoryName: String? = nil
    ) -> Int {
        counts.withLock { table in
            var total = 0
            for (key, value) in table where value > 0 {
                guard key.modelID == id else { continue }
                if let version, key.version != version { continue }
                if let directoryName, key.directoryName != directoryName { continue }
                total += value
            }
            return total
        }
    }
}

// MARK: - ModelLease & ResidentModelInfo

/// Reference-counted lease keeping compiled `MLModel` instances resident and their on-disk
/// generation directory pinned while inference runs.
public final class ModelLease: @unchecked Sendable {
    public let modelID: String
    public let version: String
    public let computeUnits: MLComputeUnits
    public let componentComputeUnits: [String: MLComputeUnits]
    public let models: [String: MLModel]
    public let assetsDirectory: URL

    private let directoryName: String
    private let registry: ModelLeaseRegistry
    private let released = OSAllocatedUnfairLock(initialState: false)
    private let onRelease: @Sendable () -> Void

    package init(
        modelID: String,
        version: String,
        directoryName: String,
        computeUnits: MLComputeUnits,
        componentComputeUnits: [String: MLComputeUnits],
        models: [String: MLModel],
        assetsDirectory: URL,
        registry: ModelLeaseRegistry,
        onRelease: @escaping @Sendable () -> Void
    ) {
        self.modelID = modelID
        self.version = version
        self.directoryName = directoryName
        self.computeUnits = computeUnits
        self.componentComputeUnits = componentComputeUnits
        self.models = models
        self.assetsDirectory = assetsDirectory
        self.registry = registry
        self.onRelease = onRelease
    }

    /// Idempotently releases this lease, decrementing the synchronous lease registry and
    /// scheduling idle-eviction and deferred superseded-generation cleanup on `ModelRuntime`.
    public func release() {
        let shouldRelease = released.withLock { alreadyReleased -> Bool in
            if alreadyReleased { return false }
            alreadyReleased = true
            return true
        }
        guard shouldRelease else { return }
        registry.release(modelID: modelID, version: version, directoryName: directoryName)
        onRelease()
    }

    deinit {
        release()
    }
}

public struct ResidentModelInfo: Equatable, Sendable {
    public let modelID: String
    public let version: String
    public let weightClass: ModelWeightClass
    public let computeUnits: MLComputeUnits
    public let leaseCount: Int
    public let loadedAt: Date
    public let lastUsedAt: Date
    public let componentNames: [String]

    public init(
        modelID: String,
        version: String,
        weightClass: ModelWeightClass,
        computeUnits: MLComputeUnits,
        leaseCount: Int,
        loadedAt: Date,
        lastUsedAt: Date,
        componentNames: [String]
    ) {
        self.modelID = modelID
        self.version = version
        self.weightClass = weightClass
        self.computeUnits = computeUnits
        self.leaseCount = leaseCount
        self.loadedAt = loadedAt
        self.lastUsedAt = lastUsedAt
        self.componentNames = componentNames
    }
}

// MARK: - Idle Timeouts & Memory Tier

package struct ModelRuntimeIdleTimeouts: Equatable, Sendable {
    package let light: Duration
    package let medium: Duration
    package let heavy: Duration

    package init(light: Duration, medium: Duration, heavy: Duration) {
        self.light = light
        self.medium = medium
        self.heavy = heavy
    }

    package func timeout(for weightClass: ModelWeightClass) -> Duration {
        switch weightClass {
        case .light: light
        case .medium: medium
        case .heavy: heavy
        }
    }

    package static func defaults(for physicalMemoryBytes: UInt64) -> ModelRuntimeIdleTimeouts {
        let gib: UInt64 = 1024 * 1024 * 1024
        if physicalMemoryBytes <= 8 * gib {
            return ModelRuntimeIdleTimeouts(light: .seconds(60), medium: .seconds(30), heavy: .seconds(30))
        } else if physicalMemoryBytes < 32 * gib {
            return ModelRuntimeIdleTimeouts(light: .seconds(300), medium: .seconds(300), heavy: .seconds(120))
        } else {
            return ModelRuntimeIdleTimeouts(light: .seconds(300), medium: .seconds(300), heavy: .seconds(180))
        }
    }
}

// MARK: - ModelRuntime Actor

/// Manages on-demand Core ML model loading, host-RAM-aware LRU eviction, idle unloading,
/// compute-unit fallback caching, memory pressure eviction, and lease coordination with `ModelStore`.
public actor ModelRuntime {
    public static let shared = ModelRuntime(
        store: .shared,
        memoryPressureHandler: { level in
            await AnalysisScheduler.shared.setMemoryPressureCritical(level == .critical)
        }
    )

    // MARK: Memory-pressure observers (Workstream A contract)

    /// Static, lock-guarded observer list so caches that outlive any single `ModelRuntime`
    /// instance (`SAM2MatteProvider.embeddingLRU`, `MaskTrackFrameCache`, …) can subscribe
    /// once and purge on `.warning` / `.critical` without actor hops at registration time.
    private static let memoryPressureObservers = OSAllocatedUnfairLock<[@Sendable (DispatchSource.MemoryPressureEvent) -> Void]>(
        initialState: []
    )

    /// Registers `handler` to run synchronously on every applied memory-pressure transition
    /// (`.normal`, `.warning`, `.critical`). Handlers must be fast and non-blocking; hop to
    /// an actor/task for heavier work. There is no removal API — register singletons once.
    public static func addMemoryPressureObserver(_ handler: @escaping @Sendable (DispatchSource.MemoryPressureEvent) -> Void) {
        memoryPressureObservers.withLock { $0.append(handler) }
    }

    private static func notifyMemoryPressureObservers(_ level: MemoryPressureLevel) {
        let event: DispatchSource.MemoryPressureEvent = switch level {
        case .normal: .normal
        case .warning: .warning
        case .critical: .critical
        }
        let handlers = memoryPressureObservers.withLock { $0 }
        for handler in handlers {
            handler(event)
        }
    }

    package enum MemoryTier: Equatable, Sendable {
        case compact   // <= 8 GiB
        case standard  // > 8 GiB && < 32 GiB
        case large     // >= 32 GiB

        package init(physicalMemoryBytes: UInt64) {
            let gib: UInt64 = 1024 * 1024 * 1024
            if physicalMemoryBytes <= 8 * gib {
                self = .compact
            } else if physicalMemoryBytes < 32 * gib {
                self = .standard
            } else {
                self = .large
            }
        }
    }

    private struct ResidentKey: Hashable, Sendable {
        let modelID: String
        let version: String
        let directoryName: String
        let preference: ModelComputePreference
    }

    private struct ComputeCacheKey: Hashable, Sendable {
        let modelID: String
        let version: String
        let componentName: String
        let osVersion: String
        let requestedPreference: ModelComputePreference
    }

    private struct LoadedBundle: @unchecked Sendable {
        let models: [String: MLModel]
        let componentComputeUnits: [String: MLComputeUnits]
        let summaryComputeUnits: MLComputeUnits
    }

    private struct ResidentEntry: @unchecked Sendable {
        let key: ResidentKey
        let weightClass: ModelWeightClass
        let computeUnits: MLComputeUnits
        let componentComputeUnits: [String: MLComputeUnits]
        let models: [String: MLModel]
        let assetsDirectory: URL
        let loadedAt: Date
        var lastUsedAt: Date
        var leaseCount: Int
        var idleToken: UInt64 = 0
        var idleTask: Task<Void, Never>?
    }

    private final class LoadWaiterGate: @unchecked Sendable {
        private enum State {
            case pending
            case waiting(CheckedContinuation<ModelLease, any Error>)
            case cancelledBeforeWait
            case resolved(Result<ModelLease, any Error>)
        }

        private let state = OSAllocatedUnfairLock<State>(initialState: .pending)

        func install(_ continuation: CheckedContinuation<ModelLease, any Error>) -> Bool {
            let earlyResult: Result<ModelLease, any Error>? = state.withLock { current in
                switch current {
                case .pending:
                    current = .waiting(continuation)
                    return nil
                case .cancelledBeforeWait:
                    let failure: Result<ModelLease, any Error> = .failure(CancellationError())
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
            let continuation: CheckedContinuation<ModelLease, any Error>? = state.withLock { current in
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

        func resolve(_ result: Result<ModelLease, any Error>) -> Bool {
            let outcome: (continuation: CheckedContinuation<ModelLease, any Error>?, delivered: Bool) = state.withLock { current in
                switch current {
                case .waiting(let cont):
                    current = .resolved(result)
                    return (cont, true)
                case .pending:
                    current = .resolved(result)
                    return (nil, true)
                case .cancelledBeforeWait, .resolved:
                    return (nil, false)
                }
            }
            if let continuation = outcome.continuation {
                continuation.resume(with: result)
            }
            return outcome.delivered
        }
    }

    private struct InFlightLoad {
        let id: UUID
        let key: ResidentKey
        let installation: ActiveModelInstallation
        let weightClass: ModelWeightClass
        var waiters: [UUID: LoadWaiterGate]
        var task: Task<Void, Never>?
    }

    private let store: ModelStore
    private let memoryTier: MemoryTier
    private let idleTimeouts: ModelRuntimeIdleTimeouts
    private let osVersionProvider: @Sendable () -> String
    private let environmentProvider: @Sendable () -> [String: String]
    private let modelLoader: @Sendable (URL, MLModelConfiguration) async throws -> MLModel
    private let leaseRegistry: ModelLeaseRegistry
    private let memoryPressureHandler: (@Sendable (MemoryPressureLevel) async -> Void)?
    private final class MemoryPressureSourceHandle: @unchecked Sendable {
        let source: any DispatchSourceMemoryPressure

        init(_ source: any DispatchSourceMemoryPressure) {
            self.source = source
        }

        func cancel() {
            source.cancel()
        }
    }

    private let memoryPressureSequence = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    private let memoryPressureSource: MemoryPressureSourceHandle?

    private var defaultComputePreference: ModelComputePreference?
    private var residents: [ResidentKey: ResidentEntry] = [:]
    private var inFlightLoads: [ResidentKey: InFlightLoad] = [:]
    private var workingComputeUnits: [ComputeCacheKey: MLComputeUnits] = [:]
    private var loggedOSRewarmKeys: Set<String> = []
    private var nextIdleToken: UInt64 = 1
    private var lastAppliedMemoryPressureSequence: UInt64 = 0
    private var pendingMemoryPressureDelivery: (sequence: UInt64, level: MemoryPressureLevel)?
    private var memoryPressureDeliveryTask: Task<Void, Never>?

    package init(
        store: ModelStore,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
        osVersionProvider: @escaping @Sendable () -> String = { ProcessInfo.processInfo.operatingSystemVersionString },
        idleTimeouts: ModelRuntimeIdleTimeouts? = nil,
        modelLoader: @escaping @Sendable (URL, MLModelConfiguration) async throws -> MLModel = { url, config in
            try await MLModel.load(contentsOf: url, configuration: config)
        },
        leaseRegistry: ModelLeaseRegistry = .shared,
        memoryPressureHandler: (@Sendable (MemoryPressureLevel) async -> Void)? = nil,
        installSystemMemoryPressureSource: Bool = true,
        environmentProvider: @escaping @Sendable () -> [String: String] = { ProcessInfo.processInfo.environment }
    ) {
        self.store = store
        self.memoryTier = MemoryTier(physicalMemoryBytes: physicalMemoryBytes)
        self.idleTimeouts = idleTimeouts ?? ModelRuntimeIdleTimeouts.defaults(for: physicalMemoryBytes)
        self.osVersionProvider = osVersionProvider
        self.environmentProvider = environmentProvider
        self.modelLoader = modelLoader
        self.leaseRegistry = leaseRegistry
        self.memoryPressureHandler = memoryPressureHandler

        if installSystemMemoryPressureSource {
            let source = DispatchSource.makeMemoryPressureSource(
                eventMask: [.normal, .warning, .critical],
                queue: .global(qos: .utility)
            )
            self.memoryPressureSource = MemoryPressureSourceHandle(source)
            let sequenceLock = self.memoryPressureSequence
            source.setEventHandler { [weak self, weak source] in
                guard let self, let source else { return }
                let flags = source.data
                let level: MemoryPressureLevel
                if flags.contains(.critical) {
                    level = .critical
                } else if flags.contains(.warning) {
                    level = .warning
                } else {
                    level = .normal
                }
                let sequence = sequenceLock.withLock { current -> UInt64 in
                    current &+= 1
                    return current
                }
                Task {
                    await self.handleMemoryPressure(level, sequence: sequence)
                }
            }
            source.resume()
        } else {
            self.memoryPressureSource = nil
        }
    }

    deinit {
        memoryPressureSource?.cancel()
        memoryPressureDeliveryTask?.cancel()
        for entry in residents.values {
            entry.idleTask?.cancel()
        }
        for load in inFlightLoads.values {
            load.task?.cancel()
            for waiter in load.waiters.values {
                waiter.cancel()
            }
        }
    }

    // MARK: - Public API

    /// Acquires a resident lease for `id`, using the weight class declared in `ModelManifest`.
    public func acquire(
        id: String,
        preference: ModelComputePreference = .automatic
    ) async throws -> ModelLease {
        let installation = try await store.activeInstallation(id: id)
        return try await acquire(
            installation: installation,
            weightClass: installation.weightClass,
            preference: preference
        )
    }

    /// Acquires a resident lease for `id`, loading from compiled `.mlmodelc` on demand while
    /// enforcing RAM-tier eviction, concurrent load coalescing, and compute-unit fallback.
    public func acquire(
        id: String,
        weightClass: ModelWeightClass,
        preference: ModelComputePreference = .automatic
    ) async throws -> ModelLease {
        let installation = try await store.activeInstallation(id: id)
        return try await acquire(
            installation: installation,
            weightClass: weightClass,
            preference: preference
        )
    }

    /// Updates the default compute-unit preference and evicts unleased resident models so the
    /// next load picks up the new preference.
    public func setDefaultComputePreference(_ preference: ModelComputePreference) {
        defaultComputePreference = preference
        evictUnused()
    }

    /// Immediately evicts all unleased (`leaseCount == 0`) models matching `weightClasses`.
    public func evictUnused(weightClasses: Set<ModelWeightClass> = [.heavy, .medium, .light]) {
        var keysToEvict: [ResidentKey] = []
        for (key, entry) in residents where entry.leaseCount == 0 && weightClasses.contains(entry.weightClass) {
            keysToEvict.append(key)
        }
        for key in keysToEvict {
            removeResident(for: key)
        }
    }

    /// Returns a snapshot of currently resident models.
    public func residentSummary() -> [ResidentModelInfo] {
        residents.values
            .map { entry in
                ResidentModelInfo(
                    modelID: entry.key.modelID,
                    version: entry.key.version,
                    weightClass: entry.weightClass,
                    computeUnits: entry.computeUnits,
                    leaseCount: entry.leaseCount,
                    loadedAt: entry.loadedAt,
                    lastUsedAt: entry.lastUsedAt,
                    componentNames: entry.models.keys.sorted()
                )
            }
            .sorted { lhs, rhs in
                if lhs.modelID != rhs.modelID { return lhs.modelID < rhs.modelID }
                return lhs.version < rhs.version
            }
    }

    /// Synchronously reports whether any active lease currently pins `id` (optionally filtered by `version`).
    public nonisolated func hasActiveLease(id: String, version: String? = nil) -> Bool {
        leaseRegistry.hasActiveLease(id: id, version: version, directoryName: nil)
    }

    /// Returns the cached working compute units for a component on the current OS version and preference.
    package func cachedComputeUnits(
        modelID: String,
        version: String,
        component: String,
        preference: ModelComputePreference = .automatic
    ) -> MLComputeUnits? {
        let key = ComputeCacheKey(
            modelID: modelID,
            version: version,
            componentName: component,
            osVersion: osVersionProvider(),
            requestedPreference: preference
        )
        return workingComputeUnits[key]
    }

    /// Test and system entry point for memory-pressure events.
    package func handleMemoryPressure(_ level: MemoryPressureLevel) async {
        let sequence = memoryPressureSequence.withLock { current -> UInt64 in
            current &+= 1
            return current
        }
        await handleMemoryPressure(level, sequence: sequence)
    }

    private func handleMemoryPressure(_ level: MemoryPressureLevel, sequence: UInt64) async {
        guard sequence > lastAppliedMemoryPressureSequence else { return }
        lastAppliedMemoryPressureSequence = sequence

        Self.notifyMemoryPressureObservers(level)

        switch level {
        case .normal:
            LuttyLog.models.notice("Memory pressure returned to normal.")
        case .warning, .critical:
            LuttyLog.models.notice("Memory pressure '\(level.rawValue, privacy: .public)' received; evicting unleased ML models.")
            evictUnused()
        }

        guard level != .warning, let handler = memoryPressureHandler else { return }
        pendingMemoryPressureDelivery = (sequence, level)
        if memoryPressureDeliveryTask == nil {
            memoryPressureDeliveryTask = Task { [weak self] in
                await self?.drainMemoryPressureDeliveries(handler: handler)
            }
        }
        if let deliveryTask = memoryPressureDeliveryTask {
            await deliveryTask.value
        }
    }

    private func drainMemoryPressureDeliveries(
        handler: @escaping @Sendable (MemoryPressureLevel) async -> Void
    ) async {
        while let next = pendingMemoryPressureDelivery {
            pendingMemoryPressureDelivery = nil
            await handler(next.level)
        }
        memoryPressureDeliveryTask = nil
    }

    // MARK: - Internal Acquire & Coalescing

    private func acquire(
        installation: ActiveModelInstallation,
        weightClass: ModelWeightClass,
        preference: ModelComputePreference
    ) async throws -> ModelLease {
        try Task.checkCancellation()
        guard !installation.compiledComponents.isEmpty else {
            throw ModelRuntimeError.noComponents(installation.modelID)
        }

        let effectivePreference = resolveGlobalPreference(requested: preference)
        let key = ResidentKey(
            modelID: installation.modelID,
            version: installation.version,
            directoryName: installation.directoryName,
            preference: effectivePreference
        )

        // Fast path: already resident.
        if let lease = checkoutExistingResident(for: key) {
            return lease
        }

        let waiterID = UUID()
        let gate = LoadWaiterGate()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldRegister = gate.install(continuation)
                guard shouldRegister else { return }
                self.enqueueLoadWaiter(
                    waiterID: waiterID,
                    gate: gate,
                    key: key,
                    installation: installation,
                    weightClass: weightClass
                )
            }
        } onCancel: {
            gate.cancel()
            Task {
                await self.cancelLoadWaiter(key: key, waiterID: waiterID)
            }
        }
    }

    private func resolveGlobalPreference(requested: ModelComputePreference) -> ModelComputePreference {
        if requested != .automatic {
            return requested
        }
        if let envOverride = ModelComputePreference.environmentOverride(environment: environmentProvider()) {
            return envOverride
        }
        if let defaultComputePreference {
            return defaultComputePreference
        }
        if let configured = SettingsStore.shared.string(for: "models.computeUnits"),
           let preference = ModelComputePreference(rawValue: configured)
               ?? ModelComputePreference.parseEnvironmentValue(configured) {
            return preference
        }
        return .automatic
    }

    private func checkoutExistingResident(for key: ResidentKey) -> ModelLease? {
        guard var entry = residents[key] else { return nil }
        entry.idleTask?.cancel()
        entry.idleTask = nil
        entry.leaseCount += 1
        entry.lastUsedAt = Date()
        residents[key] = entry

        leaseRegistry.acquire(
            modelID: key.modelID,
            version: key.version,
            directoryName: key.directoryName
        )
        return makeLease(for: entry)
    }

    private func enqueueLoadWaiter(
        waiterID: UUID,
        gate: LoadWaiterGate,
        key: ResidentKey,
        installation: ActiveModelInstallation,
        weightClass: ModelWeightClass
    ) {
        guard !gate.isFinished else { return }

        // Re-check resident table in case a load finished while we waited to enter the actor.
        if let lease = checkoutExistingResident(for: key) {
            if !gate.resolve(.success(lease)) {
                lease.release()
            }
            return
        }

        // Coalesce onto an existing in-flight load for the same generation + preference.
        if var existing = inFlightLoads[key] {
            existing.waiters[waiterID] = gate
            inFlightLoads[key] = existing
            return
        }

        // Evict stale unleased versions of this same model and enforce RAM-tier budget before loading.
        evictUnleasedForModel(id: key.modelID, keeping: key)
        enforceMemoryBudgetBeforeLoading(weightClass: weightClass)

        // Pin a temporary lease on this generation directory while Core ML loads .mlmodelc files.
        leaseRegistry.acquire(
            modelID: key.modelID,
            version: key.version,
            directoryName: key.directoryName
        )

        let osVersion = osVersionProvider()
        logOSUpgradeRewarmIfNeeded(installation: installation, currentOSVersion: osVersion)

        // Snapshot cached compute units for each component so the off-actor load task has them.
        var cachedUnits: [String: MLComputeUnits] = [:]
        for componentName in installation.compiledComponents.keys {
            let cacheKey = ComputeCacheKey(
                modelID: installation.modelID,
                version: installation.version,
                componentName: componentName,
                osVersion: osVersion,
                requestedPreference: key.preference
            )
            if let units = workingComputeUnits[cacheKey] {
                cachedUnits[componentName] = units
            }
        }

        let loadID = UUID()
        let loader = self.modelLoader
        let registry = self.leaseRegistry
        let loadTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<LoadedBundle, any Error>
            do {
                let bundle = try await Self.loadComponents(
                    installation: installation,
                    globalPreference: key.preference,
                    cachedUnits: cachedUnits,
                    modelLoader: loader
                )
                result = .success(bundle)
            } catch {
                result = .failure(error)
            }
            if let self {
                await self.finishInFlightLoad(
                    loadID: loadID,
                    key: key,
                    installation: installation,
                    weightClass: weightClass,
                    osVersion: osVersion,
                    result: result
                )
            } else {
                registry.release(
                    modelID: key.modelID,
                    version: key.version,
                    directoryName: key.directoryName
                )
            }
        }

        inFlightLoads[key] = InFlightLoad(
            id: loadID,
            key: key,
            installation: installation,
            weightClass: weightClass,
            waiters: [waiterID: gate],
            task: loadTask
        )
    }

    private func cancelLoadWaiter(key: ResidentKey, waiterID: UUID) {
        guard var load = inFlightLoads[key],
              load.waiters.removeValue(forKey: waiterID) != nil else {
            return
        }
        if load.waiters.isEmpty {
            inFlightLoads.removeValue(forKey: key)
            load.task?.cancel()
        } else {
            inFlightLoads[key] = load
        }
    }

    private func finishInFlightLoad(
        loadID: UUID,
        key: ResidentKey,
        installation: ActiveModelInstallation,
        weightClass: ModelWeightClass,
        osVersion: String,
        result: Result<LoadedBundle, any Error>
    ) {
        defer {
            // Always release the temporary load-in-progress registry pin AFTER any waiter leases are registered.
            leaseRegistry.release(
                modelID: key.modelID,
                version: key.version,
                directoryName: key.directoryName
            )
        }

        guard let currentLoad = inFlightLoads[key], currentLoad.id == loadID else {
            // This load was already cancelled and removed (or superseded by a newer load).
            scheduleDeferredPrune(modelID: key.modelID)
            return
        }
        inFlightLoads.removeValue(forKey: key)
        let activeWaiters = currentLoad.waiters.values.filter { !$0.isFinished }

        switch result {
        case .failure(let error):
            for waiter in activeWaiters {
                _ = waiter.resolve(.failure(error))
            }
            scheduleDeferredPrune(modelID: key.modelID)

        case .success(let bundle):
            // Cache working compute units per (modelID, version, componentName, osVersion, requestedPreference).
            for (componentName, units) in bundle.componentComputeUnits {
                let cacheKey = ComputeCacheKey(
                    modelID: key.modelID,
                    version: key.version,
                    componentName: componentName,
                    osVersion: osVersion,
                    requestedPreference: key.preference
                )
                workingComputeUnits[cacheKey] = units
            }

            guard !activeWaiters.isEmpty else {
                // Every waiter cancelled before load completed; don't pin an unwanted model.
                scheduleDeferredPrune(modelID: key.modelID)
                return
            }

            // Re-enforce eviction and RAM-tier budget right before publishing the new resident.
            evictUnleasedForModel(id: key.modelID, keeping: key)
            enforceMemoryBudgetBeforeLoading(weightClass: weightClass)

            let now = Date()
            var entry = ResidentEntry(
                key: key,
                weightClass: weightClass,
                computeUnits: bundle.summaryComputeUnits,
                componentComputeUnits: bundle.componentComputeUnits,
                models: bundle.models,
                assetsDirectory: installation.assetsDirectory,
                loadedAt: now,
                lastUsedAt: now,
                leaseCount: 0
            )

            // Register one lease per live waiter before delivering them.
            var deliveredLeases: [(LoadWaiterGate, ModelLease)] = []
            deliveredLeases.reserveCapacity(activeWaiters.count)
            for waiter in activeWaiters {
                entry.leaseCount += 1
                leaseRegistry.acquire(
                    modelID: key.modelID,
                    version: key.version,
                    directoryName: key.directoryName
                )
                let lease = makeLease(for: entry)
                deliveredLeases.append((waiter, lease))
            }
            residents[key] = entry

            for (waiter, lease) in deliveredLeases {
                if !waiter.resolve(.success(lease)) {
                    lease.release()
                }
            }
        }
    }

    private func makeLease(for entry: ResidentEntry) -> ModelLease {
        let key = entry.key
        return ModelLease(
            modelID: key.modelID,
            version: key.version,
            directoryName: key.directoryName,
            computeUnits: entry.computeUnits,
            componentComputeUnits: entry.componentComputeUnits,
            models: entry.models,
            assetsDirectory: entry.assetsDirectory,
            registry: leaseRegistry
        ) { [weak self] in
            Task {
                await self?.handleLeaseReleased(for: key)
            }
        }
    }

    private func handleLeaseReleased(for key: ResidentKey) {
        if var entry = residents[key] {
            entry.leaseCount = max(0, entry.leaseCount - 1)
            entry.lastUsedAt = Date()
            if entry.leaseCount == 0 {
                let token = nextIdleToken
                nextIdleToken &+= 1
                entry.idleToken = token
                entry.idleTask?.cancel()
                let timeout = idleTimeouts.timeout(for: entry.weightClass)
                entry.idleTask = Task { [weak self] in
                    do {
                        try await Task.sleep(for: timeout)
                    } catch {
                        return
                    }
                    await self?.evictIfIdle(key: key, expectedToken: token)
                }
            }
            residents[key] = entry
        }

        // Check if this generation was superseded while leased and prune unleased old generations.
        if !leaseRegistry.hasActiveLease(id: key.modelID, version: key.version, directoryName: key.directoryName) {
            scheduleDeferredPrune(modelID: key.modelID, supersededCheckKey: key)
        }
    }

    private func evictIfIdle(key: ResidentKey, expectedToken: UInt64) {
        guard let entry = residents[key],
              entry.leaseCount == 0,
              entry.idleToken == expectedToken else {
            return
        }
        removeResident(for: key)
    }

    private func scheduleDeferredPrune(modelID: String, supersededCheckKey: ResidentKey? = nil) {
        let store = self.store
        Task.detached(priority: .utility) { [weak self] in
            if let checkKey = supersededCheckKey,
               let active = try? await store.activeInstallation(id: modelID) {
                // Releasing the active generation, which happens per frame in depth and mask runs, frees nothing.
                guard active.directoryName != checkKey.directoryName else { return }
                await self?.evictSupersededResidentIfUnleased(key: checkKey)
            }
            await store.pruneSupersededGenerations(id: modelID)
        }
    }

    private func evictSupersededResidentIfUnleased(key: ResidentKey) {
        guard let entry = residents[key], entry.leaseCount == 0 else { return }
        removeResident(for: key)
    }

    // MARK: - RAM-Tier Eviction

    private func evictUnleasedForModel(id: String, keeping keepKey: ResidentKey) {
        let staleKeys = residents.compactMap { key, entry -> ResidentKey? in
            guard key.modelID == id, key != keepKey, entry.leaseCount == 0 else { return nil }
            return key
        }
        for key in staleKeys {
            removeResident(for: key)
        }
    }

    private func enforceMemoryBudgetBeforeLoading(weightClass: ModelWeightClass) {
        switch (memoryTier, weightClass) {
        case (_, .light):
            return

        case (.compact, .heavy), (.compact, .medium):
            // <= 8 GiB: max 1 .heavy OR 1 .medium resident (mutually exclusive).
            evictLRUUnleased(matching: [.heavy, .medium], targetRemainingCount: 0)

        case (.standard, .heavy), (.large, .heavy):
            // 16 GB & >= 32 GB: max 1 .heavy resident.
            evictLRUUnleased(matching: [.heavy], targetRemainingCount: 0)

        case (.standard, .medium):
            // 16 GB: max 1 .medium resident alongside 1 .heavy.
            evictLRUUnleased(matching: [.medium], targetRemainingCount: 0)

        case (.large, .medium):
            // >= 32 GB: max 2 .medium resident alongside 1 .heavy.
            evictLRUUnleased(matching: [.medium], targetRemainingCount: 1)
        }
    }

    private func evictLRUUnleased(
        matching classes: Set<ModelWeightClass>,
        targetRemainingCount: Int
    ) {
        var matchingEntries = residents.values.filter { classes.contains($0.weightClass) }
        guard matchingEntries.count > targetRemainingCount else { return }

        let evictable = matchingEntries
            .filter { $0.leaseCount == 0 }
            .sorted { lhs, rhs in
                if lhs.lastUsedAt != rhs.lastUsedAt { return lhs.lastUsedAt < rhs.lastUsedAt }
                if lhs.loadedAt != rhs.loadedAt { return lhs.loadedAt < rhs.loadedAt }
                return lhs.key.modelID < rhs.key.modelID
            }

        var remaining = matchingEntries.count
        for entry in evictable {
            guard remaining > targetRemainingCount else { break }
            removeResident(for: entry.key)
            remaining -= 1
        }
        matchingEntries.removeAll()
    }

    private func removeResident(for key: ResidentKey) {
        guard let removed = residents.removeValue(forKey: key) else { return }
        removed.idleTask?.cancel()
    }

    // MARK: - Component Loading & Fallback

    private func logOSUpgradeRewarmIfNeeded(
        installation: ActiveModelInstallation,
        currentOSVersion: String
    ) {
        let semanticVersion = Self.semanticMacOSVersion(
            from: currentOSVersion,
            fallback: ProcessInfo.processInfo.operatingSystemVersion
        )
        guard installation.receipt.macOSVersion != semanticVersion else { return }
        let marker = "\(installation.modelID)|\(installation.version)|\(semanticVersion)"
        guard loggedOSRewarmKeys.insert(marker).inserted else { return }
        LuttyLog.models.info(
            "Model '\(installation.modelID, privacy: .public)' v\(installation.version, privacy: .public) was installed on macOS \(installation.receipt.macOSVersion, privacy: .public) (current: \(semanticVersion, privacy: .public)); Core ML will re-warm system E5RT/ANE caches from .mlmodelc."
        )
    }

    private nonisolated static func semanticMacOSVersion(
        from versionString: String,
        fallback: OperatingSystemVersion
    ) -> String {
        let pattern = #"(?:^|\b)(\d+)\.(\d+)(?:\.(\d+))?\b"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(
               in: versionString,
               range: NSRange(versionString.startIndex..., in: versionString)
           ),
           let majorRange = Range(match.range(at: 1), in: versionString),
           let minorRange = Range(match.range(at: 2), in: versionString) {
            let major = versionString[majorRange]
            let minor = versionString[minorRange]
            let patch: Substring = if let patchRange = Range(match.range(at: 3), in: versionString) {
                versionString[patchRange]
            } else {
                "0"
            }
            return "\(major).\(minor).\(patch)"
        }
        return "\(fallback.majorVersion).\(fallback.minorVersion).\(fallback.patchVersion)"
    }

    private nonisolated static func loadComponents(
        installation: ActiveModelInstallation,
        globalPreference: ModelComputePreference,
        cachedUnits: [String: MLComputeUnits],
        modelLoader: @Sendable (URL, MLModelConfiguration) async throws -> MLModel
    ) async throws -> LoadedBundle {
        let sortedNames = installation.compiledComponents.keys.sorted()
        var loadedModels: [String: MLModel] = [:]
        var resolvedUnits: [String: MLComputeUnits] = [:]
        loadedModels.reserveCapacity(sortedNames.count)
        resolvedUnits.reserveCapacity(sortedNames.count)

        for name in sortedNames {
            try Task.checkCancellation()
            guard let componentURL = installation.compiledComponents[name] else { continue }

            let componentPreference: ModelComputePreference = if globalPreference != .automatic {
                globalPreference
            } else {
                installation.componentComputeUnits[name]
                    ?? installation.defaultComputeUnits
                    ?? .automatic
            }

            let baseChain = componentPreference.fallbackChain
            let candidates: [MLComputeUnits]
            if let cached = cachedUnits[name], let index = baseChain.firstIndex(of: cached) {
                candidates = Array(baseChain[index...])
            } else {
                candidates = baseChain
            }

            var attempted: [String] = []
            var lastError: (any Error)?
            var loaded: (model: MLModel, units: MLComputeUnits)?

            for units in candidates {
                try Task.checkCancellation()
                attempted.append(units.diagnosticLabel)
                let config = MLModelConfiguration()
                config.computeUnits = units
                do {
                    let model = try await modelLoader(componentURL, config)
                    loaded = (model, units)
                    break
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    lastError = error
                    LuttyLog.models.warning(
                        "Core ML load failed for '\(installation.modelID, privacy: .public)' component '\(name, privacy: .public)' on \(units.diagnosticLabel, privacy: .public): \(error.localizedDescription, privacy: .public)"
                    )
                }
            }

            guard let loaded else {
                throw ModelRuntimeError.loadFailed(
                    modelID: installation.modelID,
                    component: name,
                    attemptedUnits: attempted,
                    reason: lastError?.localizedDescription ?? "Unknown load failure."
                )
            }

            loadedModels[name] = loaded.model
            resolvedUnits[name] = loaded.units
        }

        let summaryUnits = summarizeComputeUnits(resolvedUnits, orderedNames: sortedNames)
        return LoadedBundle(
            models: loadedModels,
            componentComputeUnits: resolvedUnits,
            summaryComputeUnits: summaryUnits
        )
    }

    private nonisolated static func summarizeComputeUnits(
        _ map: [String: MLComputeUnits],
        orderedNames: [String]
    ) -> MLComputeUnits {
        let values = orderedNames.compactMap { map[$0] }
        guard let first = values.first else { return .all }
        if values.allSatisfy({ $0 == first }) {
            return first
        }
        if values.contains(.all) { return .all }
        if values.contains(.cpuAndNeuralEngine) { return .cpuAndNeuralEngine }
        if values.contains(.cpuAndGPU) { return .cpuAndGPU }
        return .cpuOnly
    }
}
