import Combine
import Foundation
import LuttyCore
import LuttyRecord
import os

@MainActor
extension Workspace {
    /// Canonical check for whether any single-file or batch export is queued or actively rendering.
    var isExportBusy: Bool {
        exporting
            || exportJobs.contains(where: { $0.status == .waiting || $0.status == .rendering })
    }

    /// Plain pause reason while Record is on air or recording, without lazily loading `RecordWorkspace`.
    var liveActivityPauseReason: LiveActivityPause? {
        LiveRecordLink.shared.pauseReason
    }

    /// Combine publishers that fire whenever playback, export, or live on-air/recording state may change.
    var backgroundAnalysisPauseTriggers: [AnyPublisher<Void, Never>] {
        [
            $playing.map { _ in () }.eraseToAnyPublisher(),
            $exporting.map { _ in () }.eraseToAnyPublisher(),
            $exportJobs.map { _ in () }.eraseToAnyPublisher(),
            LiveRecordLink.shared.$pauseReason.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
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
        let livePause: LiveActivityPause?

        init(
            reason: AnalysisScheduler.PauseReason?,
            exportBusy: Bool,
            livePause: LiveActivityPause? = nil
        ) {
            self.reason = reason
            self.exportBusy = exportBusy
            self.livePause = livePause
        }

        var isPaused: Bool { reason != nil || exportBusy || livePause != nil }

        /// Plain reason for status lines and job details while paused.
        var statusLine: String? {
            if let reason { return reason.statusLine }
            if let livePause { return livePause.statusLine }
            if exportBusy { return "Paused while exporting" }
            return nil
        }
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
    private var reportedState: PauseState?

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
        let (observerID, initialReason) = await AnalysisScheduler.shared.addSystemPauseObserver { [weak self] systemReason in
            Task { @MainActor [weak self] in
                guard let self, self.isActive, self.runEpoch == epoch else { return }
                self.schedulerPauseReason = systemReason
                self.evaluateState()
            }
        }
        if isActive, runEpoch == epoch {
            schedulerEventHandlerID = observerID
            teardownBag.storeCleanup("schedulerEventHandler") {
                Task { await AnalysisScheduler.shared.removeSystemPauseObserver(observerID) }
            }
            schedulerPauseReason = initialReason
            evaluateState()
        } else {
            await AnalysisScheduler.shared.removeSystemPauseObserver(observerID)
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
        reportedState = nil
        workspaceWatch?.cancel()
        workspaceWatch = nil
        teardownBag.cancel("resumeRefresh")
        if let handlerID = schedulerEventHandlerID {
            schedulerEventHandlerID = nil
            teardownBag.removeCleanup("schedulerEventHandler")
            Task { await AnalysisScheduler.shared.removeSystemPauseObserver(handlerID) }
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
        let livePause = workspace?.liveActivityPauseReason
        if respectScheduler, let schedulerPauseReason {
            return PauseState(reason: schedulerPauseReason, exportBusy: exportBusy, livePause: livePause)
        }
        if let livePause {
            return PauseState(reason: nil, exportBusy: exportBusy, livePause: livePause)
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
            report(state)
            if !state.isPaused { return true }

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
        // Export progress triggers this many times a second without changing the state.
        if state != reportedState { report(state) }
        if !state.isPaused {
            waiters.resumeAll(returning: true)
        }
    }

    private func report(_ state: PauseState) {
        reportedState = state
        onStateChange?(state)
    }
}
