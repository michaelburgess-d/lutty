import Combine
import Foundation
import LuttyCore
import os

@MainActor
extension Workspace {
    /// Canonical check for whether any single-file or batch export is preparing, queued, or actively rendering.
    var isExportBusy: Bool {
        exporting
            || exportPreparation != nil
            || exportJobs.contains(where: { $0.status == .waiting || $0.status == .rendering })
    }

    /// Combine publishers that fire whenever playback or export busy state may change.
    var backgroundAnalysisPauseTriggers: [AnyPublisher<Void, Never>] {
        [
            $playing.map { _ in () }.eraseToAnyPublisher(),
            $exporting.map { _ in () }.eraseToAnyPublisher(),
            $exportJobs.map { _ in () }.eraseToAnyPublisher(),
            $exportPreparation.map { _ in () }.eraseToAnyPublisher(),
        ]
    }
}

/// Event-driven pause/resume coordinator shared by background analysis controllers (`CullController`,
/// `MomentsController`, `MediaVersionsController`).
///
/// Subscribes once to `Workspace` playback/export publishers and (optionally) `AnalysisScheduler` system
/// pause events, replacing main-actor polling loops with zero-cost continuation suspension.
@MainActor
final class BackgroundAnalysisGate {
    struct PauseState: Equatable, Sendable {
        let reason: AnalysisScheduler.PauseReason?
        let exportBusy: Bool

        var isPaused: Bool { reason != nil || exportBusy }
    }

    private final class WaiterStore: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock()
        private var continuations: [UUID: CheckedContinuation<Bool, Never>] = [:]
        private var cancelledIDs: Set<UUID> = []

        func insert(_ continuation: CheckedContinuation<Bool, Never>, for id: UUID) {
            lock.lock()
            if cancelledIDs.remove(id) != nil {
                lock.unlock()
                continuation.resume(returning: false)
                return
            }
            continuations[id] = continuation
            lock.unlock()
        }

        func cancel(id: UUID) {
            lock.lock()
            if let continuation = continuations.removeValue(forKey: id) {
                lock.unlock()
                continuation.resume(returning: false)
            } else {
                cancelledIDs.insert(id)
                lock.unlock()
            }
        }

        func clearCancelMarker(id: UUID) {
            lock.lock()
            cancelledIDs.remove(id)
            lock.unlock()
        }

        func resumeAll(returning value: Bool) {
            lock.lock()
            let pending = Array(continuations.values)
            continuations.removeAll()
            lock.unlock()
            for continuation in pending {
                continuation.resume(returning: value)
            }
        }
    }

    private weak var workspace: Workspace?
    private let respectScheduler: Bool
    private let teardownBag = KeyedTaskBag()
    private let waiters = WaiterStore()

    private var isActive = false
    private var runEpoch: UInt64 = 0
    private(set) var userPaused = false
    private(set) var overridePause = false
    private var schedulerPauseReason: AnalysisScheduler.PauseReason?
    private var schedulerEventHandlerID: UUID?
    private var workspaceWatch: AnyCancellable?
    private var onStateChange: ((PauseState) -> Void)?

    init(workspace: Workspace, respectScheduler: Bool = true) {
        self.workspace = workspace
        self.respectScheduler = respectScheduler
    }

    deinit {
        teardownBag.cancelAll()
        waiters.resumeAll(returning: false)
    }

    /// Synchronously activates workspace playback/export observation for a new run.
    func beginSync(onStateChange: ((PauseState) -> Void)? = nil) {
        stop()
        runEpoch &+= 1
        isActive = true
        self.onStateChange = onStateChange
        if let workspace {
            // `@Published` emits in `willSet`, so re-evaluate on the next main-queue turn after mutation.
            workspaceWatch = Publishers.MergeMany(workspace.backgroundAnalysisPauseTriggers)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.evaluateState()
                    }
                }
        }
        evaluateState()
    }

    /// Attaches `AnalysisScheduler` system-pause observation for the active run started by `beginSync`
    /// (or starts a fresh run if `beginSync` was not called first).
    func attachScheduler() async {
        guard respectScheduler, isActive else { return }
        let epoch = runEpoch
        let initialReason = await AnalysisScheduler.shared.currentSystemPauseReason()
        guard isActive, runEpoch == epoch else { return }
        schedulerPauseReason = initialReason
        evaluateState()

        let handlerID = await AnalysisScheduler.shared.addEventHandler { [weak self] _, event in
            switch event {
            case .paused, .resumed:
                Task { @MainActor [weak self] in
                    guard let self, self.isActive, self.runEpoch == epoch else { return }
                    let systemReason = await AnalysisScheduler.shared.currentSystemPauseReason()
                    guard self.isActive, self.runEpoch == epoch else { return }
                    self.schedulerPauseReason = systemReason
                    self.evaluateState()
                }
            default:
                break
            }
        }
        if isActive, runEpoch == epoch {
            schedulerEventHandlerID = handlerID
            teardownBag.storeCleanup("schedulerEventHandler") {
                Task { await AnalysisScheduler.shared.removeEventHandler(handlerID) }
            }
        } else {
            await AnalysisScheduler.shared.removeEventHandler(handlerID)
        }
    }

    /// Convenience for runs that start asynchronously: activates workspace observers and attaches scheduler events.
    func begin(onStateChange: ((PauseState) -> Void)? = nil) async {
        beginSync(onStateChange: onStateChange)
        await attachScheduler()
    }

    /// Stops observation, removes scheduler handlers, and unblocks any suspended waiters with `false`.
    func stop() {
        runEpoch &+= 1
        isActive = false
        userPaused = false
        overridePause = false
        schedulerPauseReason = nil
        onStateChange = nil
        workspaceWatch?.cancel()
        workspaceWatch = nil
        teardownBag.cancel("resumeRefresh")
        if let handlerID = schedulerEventHandlerID {
            schedulerEventHandlerID = nil
            teardownBag.removeCleanup("schedulerEventHandler")
            Task { await AnalysisScheduler.shared.removeEventHandler(handlerID) }
        }
        waiters.resumeAll(returning: false)
    }

    /// Evaluates the current pause state synchronously on `@MainActor`.
    func currentState() -> PauseState {
        if userPaused {
            return PauseState(reason: .userPaused, exportBusy: false)
        }
        if overridePause {
            return PauseState(reason: nil, exportBusy: false)
        }
        let exportBusy = workspace?.isExportBusy ?? false
        if respectScheduler, let schedulerPauseReason {
            return PauseState(reason: schedulerPauseReason, exportBusy: exportBusy)
        }
        if workspace?.playing == true {
            return PauseState(reason: .playbackActive, exportBusy: exportBusy)
        }
        return PauseState(reason: nil, exportBusy: exportBusy)
    }

    /// User-initiated pause (clears any previous system-hold override).
    func pause() {
        guard isActive else { return }
        userPaused = true
        overridePause = false
        evaluateState()
    }

    /// Resumes from user pause, optionally overriding system/playback/export holds (`Run Now`).
    func resume(overrideSystem: Bool = false) {
        guard isActive else { return }
        userPaused = false
        if overrideSystem {
            overridePause = true
        }
        evaluateState()
        guard !overridePause, respectScheduler else { return }
        let epoch = runEpoch
        let refreshTask = Task { @MainActor [weak self] in
            let systemReason = await AnalysisScheduler.shared.currentSystemPauseReason()
            guard let self, self.isActive, self.runEpoch == epoch else { return }
            self.schedulerPauseReason = systemReason
            self.evaluateState()
        }
        teardownBag.replace("resumeRefresh", task: refreshTask)
    }

    /// Suspends event-driven (zero polling) while paused. Returns `true` when ready to proceed,
    /// or `false` if cancelled, stopped, or `isCurrent()` becomes `false`.
    func waitWhilePaused(isCurrent: @escaping @MainActor () -> Bool = { true }) async -> Bool {
        while true {
            guard isActive, !Task.isCancelled, isCurrent() else { return false }
            let state = currentState()
            if !state.isPaused {
                onStateChange?(state)
                return true
            }
            onStateChange?(state)

            let waiterID = UUID()
            let resumed = await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    guard self.isActive, !Task.isCancelled, isCurrent() else {
                        self.waiters.clearCancelMarker(id: waiterID)
                        continuation.resume(returning: false)
                        return
                    }
                    let latest = self.currentState()
                    if !latest.isPaused {
                        self.waiters.clearCancelMarker(id: waiterID)
                        continuation.resume(returning: true)
                        return
                    }
                    self.waiters.insert(continuation, for: waiterID)
                }
            } onCancel: { [waiters] in
                waiters.cancel(id: waiterID)
            }
            waiters.clearCancelMarker(id: waiterID)
            guard resumed, isActive, !Task.isCancelled, isCurrent() else { return false }
        }
    }

    private func evaluateState() {
        guard isActive else { return }
        let state = currentState()
        onStateChange?(state)
        if !state.isPaused {
            waiters.resumeAll(returning: true)
        }
    }
}
