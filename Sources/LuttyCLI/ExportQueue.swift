import Darwin
import Foundation
import LuttyCore
import os

enum ExportQueue {
    private static let terminal: Set<String> = ["done", "failed", "cancelled"]
    private static let active: Set<String> = ["rendering", "cancelling", "publishing"]
    private static let defaultActiveStallSeconds: Double = 60
    private static let defaultSilentStallSeconds: Double = 600
    private static let maxStallAttempts = 2
    /// Stages that emit incremental progress callbacks or grow a staged file continuously.
    /// Every other stage (preparation, MKV input preparation, model downloads/compiles,
    /// depth/mask/motion analysis, thermal cooldown waits, still image encoding) uses the
    /// longer silent-stage limit.
    private static let activeProgressStages: Set<String> = [
        "loudness measurement",
        "preparing audio",
        "audio calibration",
        "video encoding",
        "finalising",
        "audio verification",
        "MKV remuxing",
        "file verification",
    ]

    private struct StallLimits: Sendable {
        let active: Double
        let silent: Double
    }

    private struct ExportStallError: Error, Sendable {
        let stage: String
        let limitSeconds: Double
    }

    private struct AttemptOutcome<T: Sendable>: Sendable {
        let result: Result<T, Error>
        let abandonedWork: Bool
    }

    private struct WatchedDirectory: Sendable {
        let url: URL
        let maxDepth: Int
    }

    private struct FileStamp: Equatable, Sendable {
        let device: Int64
        let inode: UInt64
        let size: Int64
        let mtimeSec: Int
        let mtimeNsec: Int
    }

    /// Tracks the last sign of life on a clock that pauses while the Mac sleeps.
    private final class ExportProgressTracker: Sendable {
        private struct State {
            var lastActivity: SuspendingClock.Instant = .now
            var stage: String = "preparing"
            var generation: UInt64 = 0
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func record(stage: String) {
            state.withLock { data in
                data.lastActivity = .now
                data.stage = stage
                data.generation &+= 1
            }
        }

        func recordFileProgress() {
            state.withLock { data in
                data.lastActivity = .now
            }
        }

        func status() -> (lastActivity: SuspendingClock.Instant, stage: String, generation: UInt64) {
            state.withLock { data in
                (data.lastActivity, data.stage, data.generation)
            }
        }
    }

    private static func watchedDirectories(for staging: ExportStaging) -> [WatchedDirectory] {
        [WatchedDirectory(url: staging.url, maxDepth: 2)]
    }

    /// Snapshots regular files in `directories` without following symlinks, so file growth or mtime
    /// changes count as progress during stages that cannot emit incremental callbacks.
    private static func snapshotFiles(in directories: [WatchedDirectory]) -> [String: FileStamp] {
        var result: [String: FileStamp] = [:]
        for (index, dir) in directories.enumerated() {
            let rootfd = open(dir.url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard rootfd >= 0 else { continue }
            defer { close(rootfd) }
            collectFileStamps(in: rootfd, prefix: "\(index)", depth: 0, maxDepth: dir.maxDepth, into: &result)
        }
        return result
    }

    private static func collectFileStamps(in dirfd: Int32, prefix: String, depth: Int, maxDepth: Int,
                                          into result: inout [String: FileStamp]) {
        let duplicate = dup(dirfd)
        guard duplicate >= 0 else { return }
        guard let directory = fdopendir(duplicate) else {
            close(duplicate)
            return
        }
        defer { closedir(directory) }
        while let entry = readdir(directory) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            guard !name.isEmpty, name != ".", name != ".." else { continue }
            var info = stat()
            guard fstatat(dirfd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            let kind = info.st_mode & S_IFMT
            let key = "\(prefix)/\(name)"
            if kind == S_IFREG {
                result[key] = FileStamp(
                    device: Int64(info.st_dev),
                    inode: UInt64(info.st_ino),
                    size: Int64(info.st_size),
                    mtimeSec: info.st_mtimespec.tv_sec,
                    mtimeNsec: info.st_mtimespec.tv_nsec
                )
            } else if kind == S_IFDIR, depth < maxDepth {
                let child = openat(dirfd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if child >= 0 {
                    defer { close(child) }
                    collectFileStamps(in: child, prefix: key, depth: depth + 1, maxDepth: maxDepth, into: &result)
                }
            }
        }
    }

    private static func hasFileProgress(from previous: [String: FileStamp], to current: [String: FileStamp]) -> Bool {
        for (path, stamp) in current {
            guard let old = previous[path] else { return true }
            if old != stamp { return true }
        }
        return false
    }

    /// Races the export task against cancellation and the stall watchdog without awaiting a stuck call.
    private final class AttemptCoordinator<T: Sendable>: @unchecked Sendable {
        private struct State {
            var result: Result<T, Error>?
            var workResult: Result<T, Error>?
            var workDone = false
            var continuation: CheckedContinuation<Result<T, Error>, Never>?
        }

        private let lock = OSAllocatedUnfairLock(initialState: State())

        var isWorkDone: Bool { lock.withLock { $0.workDone } }
        var workResult: Result<T, Error>? { lock.withLock { $0.workResult } }

        func completeWork(_ result: Result<T, Error>) {
            let cont: CheckedContinuation<Result<T, Error>, Never>? = lock.withLock { state in
                state.workDone = true
                state.workResult = result
                guard state.result == nil else { return nil }
                state.result = result
                let c = state.continuation
                state.continuation = nil
                return c
            }
            cont?.resume(returning: result)
        }

        func abort(_ error: Error) {
            let cont: CheckedContinuation<Result<T, Error>, Never>? = lock.withLock { state in
                guard state.result == nil else { return nil }
                state.result = .failure(error)
                let c = state.continuation
                state.continuation = nil
                return c
            }
            cont?.resume(returning: .failure(error))
        }

        func wait() async -> Result<T, Error> {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let immediate: Result<T, Error>? = lock.withLock { state in
                        if let result = state.result { return result }
                        state.continuation = continuation
                        return nil
                    }
                    if let immediate {
                        continuation.resume(returning: immediate)
                    }
                }
            } onCancel: {
                self.abort(CancellationError())
            }
        }
    }

    private static var stallLimits: StallLimits {
        if let raw = ProcessInfo.processInfo.environment["LUTTY_TEST_EXPORT_STALL_SECONDS"],
           let value = Double(raw), value.isFinite, value > 0 {
            return StallLimits(active: value, silent: value * 10)
        }
        return StallLimits(active: defaultActiveStallSeconds, silent: defaultSilentStallSeconds)
    }

    private static func stallSeconds(for stage: String, limits: StallLimits) -> Double {
        activeProgressStages.contains(stage) ? limits.active : limits.silent
    }

    private static func formattedDuration(_ seconds: Double) -> String {
        let rounded = seconds.rounded()
        if abs(seconds - rounded) < 1e-6 {
            let whole = Int(rounded)
            if whole > 60, whole.isMultiple(of: 60) {
                return "\(whole / 60) minutes"
            }
            return whole == 1 ? "1 second" : "\(whole) seconds"
        }
        let text = String(format: "%.2g", locale: Locale(identifier: "en_US_POSIX"), seconds)
        return "\(text) seconds"
    }

    private static func stallFailureError(for job: WorkspaceState.Job, stage: String, seconds: Double) -> Error {
        let fileName = URL(fileURLWithPath: job.file).itemName
        let duration = formattedDuration(seconds)
        return LuttyError.message(
            "\(fileName) stopped making progress during \(stage) (no progress for \(duration), tried twice)."
        )
    }

    private static func isCancelledInWorkspace(jobID: String, workspace: String) -> Bool {
        guard let (file, _) = try? WorkspaceRevision.open(workspace),
              let data = try? file.readToEnd(),
              let state = try? ExportQueueSnapshot.decode(data) else { return false }
        return state.jobs.first(where: { $0.id == jobID })?.status != "rendering"
    }

    static func kick(_ workspace: String) throws {
        guard !workerIsActive(workspace) else { return }
        let worker = Process()
        worker.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        worker.arguments = ["--export-worker", workspace]
        worker.standardInput = FileHandle.nullDevice
        worker.standardOutput = FileHandle.nullDevice
        worker.standardError = FileHandle.nullDevice
        try worker.run()
    }

    static func run(_ workspace: String) async throws {
        // Holding this lock for the worker's lifetime lets the next worker recover
        // interrupted jobs, even if the old process exited between publish and save.
        let lease = open(workspace + ".export-worker.lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lease >= 0 else { throw CLIError.failed("E_EXPORT", "Could not open the export worker lock.") }
        defer { close(lease) }
        while flock(lease, LOCK_EX) != 0 {
            if errno != EINTR { throw CLIError.failed("E_EXPORT", "Could not lock the export worker.") }
        }
        let store = ExportQueueStore(workspace: workspace, lease: lease)
        var claimed = try store.update { state -> Never? in
            recover(&state)
            return nil
        }.next
        var hadAbandonedWork = false
        while let job = claimed { claimed = try await run(job, store: store, hadAbandonedWork: &hadAbandonedWork) }
        if hadAbandonedWork {
            // An abandoned AVFoundation call may still sit blocked on a reader queue and hold
            // process teardown; ensure no FFmpeg child survives, then exit directly after
            // queue state is saved and the lease released.
            await FFmpegCall.terminateActiveCalls()
            close(lease)
            fflush(nil)
            Darwin._exit(0)
        }
    }

    /// Runs one job and returns the next, already claimed.
    private static func run(_ job: WorkspaceState.Job, store: ExportQueueStore,
                            hadAbandonedWork: inout Bool) async throws -> WorkspaceState.Job? {
        if let splitPaths = job.carouselSplitOutputs, !splitPaths.isEmpty {
            return try await runCarouselSplitJob(job, outputs: splitPaths.map { URL(fileURLWithPath: $0) },
                                                 store: store, hadAbandonedWork: &hadAbandonedWork)
        }
        let destination = URL(fileURLWithPath: job.output)
        let limits = stallLimits
        for attempt in 1...maxStallAttempts {
            let staging: ExportStaging
            do {
                staging = try ExportStaging(beside: destination, prefix: ".lutty-job-")
            } catch {
                return try beginPublication(job, result: .failure(error), to: destination,
                                            writing: ExportFailure.Storage(destination: destination).scratchParent,
                                            store: store).next
            }
            let staged = staging.url.appending(path: destination.lastPathComponent)
            let outcome = await encode(job, at: staged, in: staging, store: store, stallLimits: limits, attempt: attempt)
            if outcome.abandonedWork { hadAbandonedWork = true }
            if case let .failure(error) = outcome.result, outcome.abandonedWork || error is ExportStallError {
                await FFmpegCall.terminateActiveCalls()
                staging.discardAbandoned()
                if let stall = error as? ExportStallError {
                    if isCancelledInWorkspace(jobID: job.id, workspace: store.workspace) {
                        return try beginPublication(job, result: .failure(CancellationError()), to: destination,
                                                    writing: staged, store: store).next
                    }
                    if attempt < maxStallAttempts { continue }
                    let failure = stallFailureError(for: job, stage: stall.stage, seconds: stall.limitSeconds)
                    return try beginPublication(job, result: .failure(failure), to: destination,
                                                writing: staged, store: store).next
                }
                return try beginPublication(job, result: .failure(error), to: destination,
                                            writing: staged, store: store).next
            }
            defer { staging.finish() }
            let (started, next) = try beginPublication(job, result: outcome.result, to: destination,
                                                       writing: staged, store: store)
            guard let output = started else { return next }
            let publication = Result { try ExportPublication.publish(staged, expected: output.identity, to: destination) }
            // Cleared before the job shows as done, so nothing is left beside the file for whoever waits for it.
            staging.finish()
            // On the Shared list before the job shows as done, so whoever waits for the job finds it there.
            if case .success(let identity) = publication,
               ExportPublication.matches(ExportPublication.receipt(for: identity), at: destination) {
                await SharedCommands.recordCompletedJob(job, outputs: [destination])
            }
            return try finishPublication(job, output: output, publication: publication, at: destination, store: store)
        }
        return nil
    }

    private static func recover(_ state: inout ExportQueueState) {
        for index in state.jobs.indices where active.contains(state[index].status) {
            let job = state[index]
            if job.status == "cancelling" {
                state[index].status = "cancelled"
                continue
            }
            state[index].status = "failed"
            state[index].error = "Export worker stopped before it finished. Retry this job."
            guard job.status == "publishing" else { continue }
            if let splitPaths = job.carouselSplitOutputs, !splitPaths.isEmpty {
                let primary = URL(fileURLWithPath: job.publicationDestination ?? splitPaths[0])
                let splitURLs = splitPaths.map { URL(fileURLWithPath: $0) }
                let primaryBytes = job.metadata?["primaryBytes"].flatMap { Int64($0) }
                let allPresent = splitURLs.allSatisfy { UnifyObservedFile.regularFile(at: $0).map { $0.size > 0 } ?? false }
                if let identity = job.stagedIdentity,
                   ExportPublication.matches(identity, at: primary, size: primaryBytes),
                   allPresent {
                    state[index].status = "done"
                    state[index].error = nil
                    clearSpacePause(for: job, in: &state, at: index)
                    promoteLastExport(in: &state, at: index)
                    continue
                }
                let present = splitURLs.filter {
                    switch UnifyDestination.check($0) {
                    case .missing: false
                    default: true
                    }
                }
                if !present.isEmpty {
                    let listed = present.map(\.path).joined(separator: ", ")
                    state[index].error = "Export worker stopped during carousel split publication. "
                        + "The split outputs could not be confirmed (found: \(listed)). Check before retrying."
                }
                continue
            }
            let destination = URL(fileURLWithPath: job.publicationDestination ?? job.output)
            let bytes = job.metadata?["actualBytes"].flatMap { Int64($0) }
            if let identity = job.stagedIdentity, ExportPublication.matches(identity, at: destination, size: bytes) {
                state[index].status = "done"
                state[index].error = nil
                clearSpacePause(for: job, in: &state, at: index)
                promoteLastExport(in: &state, at: index)
                continue
            }
            // A restarted worker cannot verify ownership of abandoned scratch or a different public file.
            switch UnifyDestination.check(destination) {
            case .missing: break
            default:
                state[index].error = "Export worker stopped during publication. "
                    + "The output could not be confirmed. Check \(destination.path) before retrying."
            }
        }
    }

    private static func runObservedAttempt<T: Sendable>(
        jobID: String,
        store: ExportQueueStore?,
        stallLimits: StallLimits,
        watchedDirectories: [WatchedDirectory],
        work: @escaping @Sendable (@escaping @Sendable (String) -> Void) async -> Result<T, Error>
    ) async -> AttemptOutcome<T> {
        let workspace = store?.workspace
        // The claim saved this revision, with the job rendering.
        let claimed = store?.revision
        let tracker = ExportProgressTracker()
        let coordinator = AttemptCoordinator<T>()
        let pollInterval = min(Duration.milliseconds(200),
                               max(Duration.milliseconds(10), Duration.seconds(stallLimits.active) / 4))

        let workTask = Task.detached(priority: .userInitiated) {
            let result = await work { stage in tracker.record(stage: stage) }
            coordinator.completeWork(result)
        }
        let cancelTask = Task.detached(priority: .utility) {
            // Cover work runs after its video job has already finished.
            guard let workspace else { return }
            var observer = WorkspaceObserver(after: claimed)
            while !Task.isCancelled {
                do {
                    if let state = try observer.changedData(workspace).map(ExportQueueSnapshot.decode),
                       state.jobs.first(where: { $0.id == jobID })?.status != "rendering" {
                        coordinator.abort(CancellationError())
                        return
                    }
                    try await Task.sleep(for: .milliseconds(180))
                } catch is CancellationError { return }
                catch {
                    coordinator.abort(error)
                    return
                }
            }
        }
        let monitorTask = Task.detached(priority: .utility) {
            var baseline: [String: FileStamp]?
            var baselineTakenAt: SuspendingClock.Instant?
            var baselineGeneration: UInt64 = .max
            while !Task.isCancelled {
                let status = tracker.status()
                let now = SuspendingClock.now
                let stageSeconds = Self.stallSeconds(for: status.stage, limits: stallLimits)
                let stageLimit = Duration.seconds(stageSeconds)
                if status.generation != baselineGeneration {
                    baseline = Self.snapshotFiles(in: watchedDirectories)
                    baselineTakenAt = SuspendingClock.now
                    baselineGeneration = status.generation
                } else if now - status.lastActivity >= stageLimit,
                          let previous = baseline,
                          let takenAt = baselineTakenAt,
                          now - takenAt >= stageLimit / 2 {
                    let current = Self.snapshotFiles(in: watchedDirectories)
                    if Self.hasFileProgress(from: previous, to: current) {
                        baseline = current
                        baselineTakenAt = SuspendingClock.now
                        tracker.recordFileProgress()
                    } else {
                        coordinator.abort(ExportStallError(stage: status.stage, limitSeconds: stageSeconds))
                        return
                    }
                }
                try? await Task.sleep(for: pollInterval)
            }
        }
        defer {
            cancelTask.cancel()
            monitorTask.cancel()
            workTask.cancel()
        }

        let first = await coordinator.wait()
        cancelTask.cancel()
        monitorTask.cancel()
        workTask.cancel()

        // Cancellation can wake the observer just before the writer reports a full disk.
        if case let .failure(error) = first, error is CancellationError, !coordinator.isWorkDone {
            await FFmpegCall.terminateActiveCalls()
            let deadline = SuspendingClock.now + .milliseconds(150)
            while !coordinator.isWorkDone && SuspendingClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        if case let .failure(firstError) = first,
           !(firstError is ExportStallError),
           case let .failure(error)? = coordinator.workResult, ExportFailure.isDiskFull(error) {
            return AttemptOutcome(result: .failure(error), abandonedWork: false)
        }
        return AttemptOutcome(result: first, abandonedWork: !coordinator.isWorkDone)
    }

    /// Only the winning attempt can publish. A decoder that ignores cancellation
    /// can never write to the final destination, even if it eventually returns.
    static func exportCover(for job: WorkspaceState.Job, grade: Grade, to destination: URL) async throws -> [String] {
        let env = ProcessInfo.processInfo.environment
        let mode = env["LUTTY_TEST_EXPORT_STALL_MODE"]
        let limit = mode == "cover-hang" ? 0.2 : stallLimits.active
        let limits = StallLimits(active: limit, silent: limit)
        for attempt in 1...maxStallAttempts {
            try Task.checkCancellation()
            let staging = try ExportStaging(beside: destination, prefix: ".lutty-reel-")
            defer { staging.finish() }
            let staged = staging.url.appending(path: destination.lastPathComponent)
            let outcome: AttemptOutcome<[String]> = await runObservedAttempt(
                jobID: job.id, store: nil, stallLimits: limits, watchedDirectories: watchedDirectories(for: staging)
            ) { activity in
                do {
                    activity("Reel cover")
                    if mode == "cover-hang" { try await Task.sleep(for: .seconds(60)) }
                    let recipe = job.recipe
                    let cover = try await ReelCover.exportCover(
                        from: URL(fileURLWithPath: job.file), grade: grade, to: staged,
                        preset: recipe?.preset ?? "instagram-reel", aspect: recipe?.aspect ?? "keep",
                        includeLocation: (recipe?.location ?? "omit") == "include",
                        settings: recipe?.settings ?? [:]
                    )
                    try staging.recordWritten(staged)
                    return .success(cover.warnings)
                } catch { return .failure(error) }
            }
            if outcome.abandonedWork { staging.discardAbandoned() }
            if case let .failure(error) = outcome.result, let stall = error as? ExportStallError {
                if attempt < maxStallAttempts { continue }
                let failure = stallFailureError(for: job, stage: stall.stage, seconds: stall.limitSeconds)
                throw CLIError.failed("E_EXPORT", failure.localizedDescription + " The video was saved.")
            }
            let warnings = try outcome.result.get()
            try staging.publish(staged, to: destination)
            return warnings
        }
        throw CancellationError()
    }

    private static func encode(_ job: WorkspaceState.Job, at staged: URL, in staging: ExportStaging,
                               store: ExportQueueStore, stallLimits: StallLimits,
                               attempt: Int) async -> AttemptOutcome<ExportRunner.Output> {
        let watched = watchedDirectories(for: staging)
        let activeLimit = Duration.seconds(stallLimits.active)
        return await runObservedAttempt(jobID: job.id, store: store, stallLimits: stallLimits,
                                        watchedDirectories: watched) { onActivity in
            await ExportRunner.result(for: job, at: staged, in: staging, attempt: attempt,
                                      stallLimit: activeLimit, onActivity: onActivity)
        }
    }

    private static func runCarouselSplitJob(_ job: WorkspaceState.Job, outputs: [URL],
                                            store: ExportQueueStore,
                                            hadAbandonedWork: inout Bool) async throws -> WorkspaceState.Job? {
        let primary = outputs[0]
        let limits = stallLimits
        let activeLimit = Duration.seconds(limits.active)
        for attempt in 1...maxStallAttempts {
            let staging: ExportStaging
            do {
                staging = try ExportStaging(beside: primary, prefix: ".lutty-job-")
            } catch {
                return try beginPublication(job, result: .failure(error), to: primary,
                                            writing: ExportFailure.Storage(destination: primary).scratchParent,
                                            store: store).next
            }
            let watched = watchedDirectories(for: staging)
            let outcome = await runObservedAttempt(jobID: job.id, store: store, stallLimits: limits,
                                                   watchedDirectories: watched) { onActivity in
                await ExportRunner.stageCarouselSplit(for: job, outputs: outputs, in: staging, attempt: attempt,
                                                      stallLimit: activeLimit, onActivity: onActivity)
            }
            if outcome.abandonedWork { hadAbandonedWork = true }
            let stagedResult = outcome.result
            if case let .failure(error) = stagedResult, outcome.abandonedWork || error is ExportStallError {
                await FFmpegCall.terminateActiveCalls()
                staging.discardAbandoned()
                if let stall = error as? ExportStallError {
                    if isCancelledInWorkspace(jobID: job.id, workspace: store.workspace) {
                        return try beginPublication(job, result: .failure(CancellationError()), to: primary,
                                                    writing: staging.url, store: store).next
                    }
                    if attempt < maxStallAttempts { continue }
                    let failure = stallFailureError(for: job, stage: stall.stage, seconds: stall.limitSeconds)
                    return try beginPublication(job, result: .failure(failure), to: primary,
                                                writing: staging.url, store: store).next
                }
                return try beginPublication(job, result: .failure(error), to: primary,
                                            writing: staging.url, store: store).next
            }
            defer { staging.finish() }
            let outputResult = stagedResult.map(\.output)
            let stagedPrimary = (try? stagedResult.get())?.staged.slides.first?.stagedURL ?? staging.url
            let (started, next) = try beginPublication(job, result: outputResult, to: primary,
                                                       writing: stagedPrimary, store: store)
            guard let output = started, case let .success(stagedSplit) = stagedResult else { return next }
            let publication = Result {
                try ProductionExport.publishCarouselSplit(staged: stagedSplit.staged, to: outputs)
            }
            // Cleared before the job shows as done, so nothing is left beside the file for whoever waits for it.
            staging.finish()
            // On the Shared list before the job shows as done, so whoever waits for the job finds it there.
            if case .success(let published) = publication,
               let firstSlide = published.slides.first,
               outputs.allSatisfy({ UnifyObservedFile.regularFile(at: $0).map { $0.size > 0 } ?? false }),
               ExportPublication.matches(ExportPublication.receipt(for: firstSlide.identity), at: primary) {
                await SharedCommands.recordCompletedJob(job, outputs: outputs)
            }
            return try finishCarouselSplitPublication(job, output: output, publication: publication,
                                                      outputs: outputs, store: store)
        }
        return nil
    }

    private static func finishCarouselSplitPublication(
        _ job: WorkspaceState.Job,
        output: ExportRunner.Output,
        publication: Result<ProductionExport.PublishedCarouselSplit, Error>,
        outputs: [URL],
        store: ExportQueueStore
    ) throws -> WorkspaceState.Job? {
        let primary = outputs[0]
        return try store.update { state -> Never? in
            guard let index = state.jobs.firstIndex(where: { $0.id == job.id && $0.status == "publishing" }),
                  state[index].stagedIdentity == ExportPublication.receipt(for: output.identity),
                  state[index].publicationDestination == primary.path else { return nil }
            switch publication {
            case let .success(published):
                if let firstSlide = published.slides.first {
                    let receipt = ExportPublication.receipt(for: firstSlide.identity)
                    let allPresent = outputs.allSatisfy { UnifyObservedFile.regularFile(at: $0).map { $0.size > 0 } ?? false }
                    if allPresent, ExportPublication.matches(receipt, at: primary) {
                        state[index].stagedIdentity = receipt
                        state[index].deliveries = published.slides.map(\.delivery)
                        state[index].status = "done"
                        clearSpacePause(for: job, in: &state, at: index)
                    } else {
                        fail(at: index, in: &state, error: ExportPublication.error(ESTALE, at: primary), writing: primary)
                    }
                } else {
                    fail(at: index, in: &state, error: CLIError.failed("E_EXPORT", "Carousel split produced no slides."), writing: primary)
                }
            case let .failure(error):
                fail(at: index, in: &state, error: error, writing: primary)
            }
            return nil
        }.next
    }

    private static func beginPublication(_ job: WorkspaceState.Job, result: Result<ExportRunner.Output, Error>,
                                         to destination: URL, writing attemptedFile: URL,
                                         store: ExportQueueStore
    ) throws -> (value: ExportRunner.Output?, next: WorkspaceState.Job?) {
        try store.update { state in
            guard let index = state.jobs.firstIndex(where: { $0.id == job.id }) else { return nil }
            switch state[index].status {
            case "cancelling":
                if case let .failure(error) = result, ExportFailure.isDiskFull(error) {
                    fail(at: index, in: &state, error: error, writing: attemptedFile)
                } else {
                    state[index].status = "cancelled"
                }
            case "rendering":
                switch result {
                case let .success(output):
                    state[index].metadata = output.metadata
                    state[index].deliveries = output.deliveries
                    state[index].stagedIdentity = ExportPublication.receipt(for: output.identity)
                    state[index].publicationDestination = destination.path
                    state[index].status = "publishing"
                    if state[index].spaceRetryVolumes?.isEmpty == false {
                        let scratch = ExportFailure.volume(for: attemptedFile)
                        if scratch != ExportFailure.volume(for: destination),
                           state[index].spaceRetryVolumes?.remove(scratch) != nil {
                            state.pausedExportVolumes?.remove(scratch)
                        }
                    }
                    return output
                case let .failure(error):
                    fail(at: index, in: &state, error: error, writing: attemptedFile)
                }
            default: break
            }
            return nil
        }
    }

    private static func finishPublication(_ job: WorkspaceState.Job, output: ExportRunner.Output,
                                          publication: Result<UnifyFileIdentity, Error>, at destination: URL,
                                          store: ExportQueueStore) throws -> WorkspaceState.Job? {
        // The publishing transition commits the job to its final write. An exclusive copy can take
        // time, so release the workspace lock during that write and reload before recording its result.
        try store.update { state -> Never? in
            guard let index = state.jobs.firstIndex(where: { $0.id == job.id && $0.status == "publishing" }),
                  state[index].stagedIdentity == ExportPublication.receipt(for: output.identity),
                  state[index].publicationDestination == destination.path else { return nil }
            var published = false
            switch publication {
            case let .success(identity):
                let receipt = ExportPublication.receipt(for: identity)
                if ExportPublication.matches(receipt, at: destination) {
                    state[index].stagedIdentity = receipt
                    state[index].deliveries = output.deliveries.map { $0.published(at: destination) }
                    state[index].status = "done"
                    clearSpacePause(for: job, in: &state, at: index)
                    promoteLastExport(in: &state, at: index)
                    published = true
                } else {
                    fail(at: index, in: &state, error: ExportPublication.error(ESTALE, at: destination), writing: destination)
                }
            case let .failure(error):
                fail(at: index, in: &state, error: error, writing: destination)
            }
            // Sets and carousels pick their own presets, so only a plain export says what the person used last.
            // Recorded before the job shows as done, so whoever waits for it can rely on it.
            if published, job.groupID == nil, job.carouselSplitOutputs?.isEmpty ?? true, let preset = job.recipe?.preset {
                LastExportPresets.record(preset, kind: GradeEngine.isVideo(URL(fileURLWithPath: job.file)) ? .video : .photo,
                                         requestedAt: job.requestedAt)
            }
            return nil
        }.next
    }

    private static func fail(at index: Int, in state: inout ExportQueueState, error: Error, writing file: URL) {
        state[index].status = "failed"
        state[index].error = error.localizedDescription
        if let volume = ExportFailure.diskFullVolume(error, writing: file) {
            if case let .failed(message) = UnifyInterruption.classify(error, cancelRequested: false, destination: file) {
                state[index].error = message
            }
            var paused = state.pausedExportVolumes ?? []
            paused.insert(volume)
            state.pausedExportVolumes = paused
        }
    }

    private static func clearSpacePause(for job: WorkspaceState.Job, in state: inout ExportQueueState, at index: Int) {
        if let volumes = state[index].spaceRetryVolumes {
            let storage = ExportFailure.Storage(destination: URL(fileURLWithPath: job.output))
            state.pausedExportVolumes?.subtract(storage.pauses(in: volumes))
            state[index].spaceRetryVolumes = nil
        }
    }

    private static func promoteLastExport(in state: inout ExportQueueState, at index: Int) {
        guard var pending = state[index].pendingLastExport else { return }
        state[index].pendingLastExport = nil
        pending.requestedAt = state[index].requestedAt
        // An export that waited, for example for disk space, can finish after a newer one.
        if !QuickExportConfiguration.isOutdated(pending.requestedAt, by: state.lastExport?.requestedAt) {
            state.lastExport = pending
        }
    }

    static func isPaused(output: String, retrying volumesToRetry: Set<String>?, volumes: Set<String>?) -> Bool {
        guard let volumes, !volumes.isEmpty else { return false }
        let storage = ExportFailure.Storage(destination: URL(fileURLWithPath: output))
        return storage.isPaused(in: volumes, retrying: volumesToRetry ?? [])
    }

    static func wait(_ workspace: String, ids: [String], seconds: Double?) async throws -> [WorkspaceState.Job] {
        let clock = ContinuousClock()
        let deadline = seconds.map { clock.now.advanced(by: .seconds($0)) }
        var idleSince: ContinuousClock.Instant?
        var publication: (id: String, started: SuspendingClock.Instant)?
        let publishLimit = stallLimits.silent
        let requested = Set(ids)
        var restarted = false
        // Watch before the first read, so that a save after it is never missed.
        let watch = WorkspaceWatch(workspace)
        var observer = WorkspaceObserver()
        // Synchronous enqueue already kicked the worker. A standalone wait also
        // wakes an orphaned queue, including when its timeout is zero.
        var wakeOnFirstRead = seconds != nil
        var latest = Data()
        func requestedJobs() throws -> [WorkspaceState.Job] {
            let jobs = try WorkspaceLock.decodeSnapshot(latest).jobs
            let jobsByID = Dictionary(jobs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return ids.compactMap { jobsByID[$0] }
        }
        while true {
            let passStart = clock.now
            if let data = try observer.changedData(workspace) {
                // Read everything once, so that an unreadable workspace fails here rather than after the export.
                if latest.isEmpty { _ = try WorkspaceLock.decodeSnapshot(data) }
                latest = data
                let state = try ExportQueueSnapshot.decode(data)
                // The worker publishes serially. A blocked move can also stall later jobs.
                if let active = state.jobs.first(where: { $0.status == "publishing" }) {
                    if publication?.id != active.id { publication = (active.id, .now) }
                } else {
                    publication = nil
                }
                var jobsByID: [String: ExportQueueSnapshot.Job] = [:]
                for job in state.jobs where requested.contains(job.id) {
                    jobsByID[job.id] = job
                    if jobsByID.count == requested.count { break }
                }
                let jobs = try ids.map { id in
                    guard let job = jobsByID[id] else {
                        throw CLIError.failed("E_EXPORT", "Unknown export job \(id).")
                    }
                    return job
                }
                let retrying = state.jobs.reduce(into: Set<String>()) { volumes, job in
                    guard job.status == "waiting" || job.status == "rendering" || job.status == "publishing",
                          let retry = job.spaceRetryVolumes, !retry.isEmpty,
                          !isPaused(output: job.output, retrying: retry, volumes: state.pausedExportVolumes) else { return }
                    volumes.formUnion(retry)
                }
                let blocked = (state.pausedExportVolumes ?? []).subtracting(retrying)
                if jobs.allSatisfy({ job in
                    if terminal.contains(job.status) { return true }
                    guard job.status == "waiting", !blocked.isEmpty else { return false }
                    let storage = ExportFailure.Storage(destination: URL(fileURLWithPath: job.output))
                    return storage.isPaused(in: blocked, retrying: job.spaceRetryVolumes ?? [])
                }) {
                    return try requestedJobs()
                }
            }
            // Never retry or cancel an exclusive move. The disk may still complete it.
            // Explicit export wait calls already have their own caller-specified deadline.
            if deadline == nil, let publication, SuspendingClock.now - publication.started >= .seconds(publishLimit) {
                let payload = try JSONSerialization.data(withJSONObject: ["jobs": try json(requestedJobs())])
                throw CLIError.partialFailure("E_EXPORT",
                    "Stopped waiting after \(formattedDuration(publishLimit)) for export \(publication.id) to finish writing. "
                    + "The queue may still finish. Check export queue before retrying.", payload)
            }
            if wakeOnFirstRead {
                try kick(workspace)
                wakeOnFirstRead = false
            }
            if let deadline, ContinuousClock.now >= deadline { return try requestedJobs() }
            if workerIsActive(workspace) {
                idleSince = nil
            } else if let idle = idleSince, idle.duration(to: .now) >= .seconds(1) {
                if restarted { throw CLIError.failed("E_EXPORT", "The export worker stopped before updating its queue.") }
                try kick(workspace)
                restarted = true
                idleSince = nil
            } else if idleSince == nil {
                idleSince = .now
            }
            func sleep(until time: ContinuousClock.Instant, wakingFor watch: WorkspaceWatch? = nil) async throws {
                let end = deadline.map { min($0, time) } ?? time
                if let watch { try await watch.wait(until: end) } else { try await clock.sleep(until: end) }
            }
            if let watch {
                // The slower poll finds a stopped worker, and saves on volumes that report no changes.
                try await sleep(until: clock.now.advanced(by: .milliseconds(250)), wakingFor: watch)
                // A long queue of small stills saves many times a second, and so can other files in the folder.
                try await sleep(until: passStart.advanced(by: .milliseconds(20)))
            } else {
                try await sleep(until: clock.now.advanced(by: .milliseconds(50)))
            }
        }
    }

    private static func workerIsActive(_ workspace: String) -> Bool {
        let descriptor = open(workspace + ".export-worker.lock", O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        return flock(descriptor, LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }

    static func cancel(_ id: String, state: inout WorkspaceState) throws -> WorkspaceState.Job {
        guard let index = state.jobs.firstIndex(where: { $0.id == id }) else {
            throw CLIError.failed("E_EXPORT", "Unknown export job \(id).")
        }
        switch state.jobs[index].status {
        case "waiting": state.jobs[index].status = "cancelled"
        case "rendering": state.jobs[index].status = "cancelling"
        default: break
        }
        return state.jobs[index]
    }

    static func retry(_ id: String, state: inout WorkspaceState) throws -> WorkspaceState.Job {
        guard let job = state.jobs.first(where: { $0.id == id }),
              ["cancelled", "failed"].contains(job.status) else {
            throw CLIError.failed("E_EXPORT", "Retry requires a cancelled or failed export job.")
        }
        var retried = job
        retried.id = UUID().uuidString
        retried.status = "waiting"
        retried.requestedAt = Date().timeIntervalSinceReferenceDate
        retried.error = nil
        retried.metadata = nil
        retried.deliveries = nil
        retried.stagedIdentity = nil
        retried.publicationDestination = nil
        var names = ExportNames(jobs: state.jobs)
        if let splitPaths = job.carouselSplitOutputs, !splitPaths.isEmpty {
            let folder = URL(fileURLWithPath: splitPaths[0]).deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let allocated = splitPaths.map { path in
                names.allocate(URL(fileURLWithPath: path)).path
            }
            retried.carouselSplitOutputs = allocated
            retried.output = allocated[0]
        } else {
            let original = URL(fileURLWithPath: job.output)
            retried.output = names.allocate(original).path
        }
        // Other jobs that use these volumes stay waiting until the retry verifies writes there.
        let storage = ExportFailure.Storage(destination: URL(fileURLWithPath: retried.output))
        let volumes = storage.pauses(in: state.pausedExportVolumes ?? [])
        retried.spaceRetryVolumes = volumes.isEmpty ? nil : volumes
        state.jobs.append(retried)
        return retried
    }
}


extension ExportNames {
    init(jobs: [WorkspaceState.Job]) {
        let active = jobs.filter { ["waiting", "rendering", "cancelling", "publishing"].contains($0.status) }
        let urls = active.flatMap { job -> [URL] in
            if let split = job.carouselSplitOutputs, !split.isEmpty {
                return split.map { URL(fileURLWithPath: $0) }
            }
            return [URL(fileURLWithPath: job.output)]
        }
        self.init(reserving: urls)
    }
}
