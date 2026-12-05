import Darwin
import Foundation
import LuttyCore

enum ExportQueue {
    private static let terminal: Set<String> = ["done", "failed", "cancelled"]
    private static let active: Set<String> = ["rendering", "cancelling", "publishing"]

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
        try recover(workspace)
        while let job = try claim(workspace, lease: lease) {
            if let splitPaths = job.carouselSplitOutputs, !splitPaths.isEmpty {
                try await runCarouselSplitJob(job, outputs: splitPaths.map { URL(fileURLWithPath: $0) },
                                              workspace: workspace)
                continue
            }
            let destination = URL(fileURLWithPath: job.output)
            let staging: ExportStaging
            do {
                staging = try ExportStaging(beside: destination, prefix: ".lutty-job-")
            } catch {
                _ = try beginPublication(job, result: .failure(error), to: destination,
                                         writing: ExportFailure.Storage(destination: destination).scratchParent,
                                         workspace: workspace)
                continue
            }
            defer { staging.finish() }
            let staged = staging.url.appending(path: destination.lastPathComponent)
            let result = await encode(job, at: staged, in: staging, workspace: workspace)
            guard let output = try beginPublication(job, result: result, to: destination,
                                                    writing: staged, workspace: workspace)
            else { continue }
            let publication = Result { try ExportPublication.publish(staged, expected: output.identity, to: destination) }
            try finishPublication(job, output: output, publication: publication, at: destination, workspace: workspace)
        }
    }

    private static func claim(_ workspace: String, lease: Int32) throws -> WorkspaceState.Job? {
        let lock = try WorkspaceLock(workspace)
        var state = try lock.load()
        guard let index = state.jobs.firstIndex(where: { $0.status == "waiting" && !isPaused($0, in: state) }) else {
            // An enqueue that saves after this empty check must see an idle worker.
            try withExtendedLifetime(lock) {
                guard flock(lease, LOCK_UN) == 0 else { throw POSIXError(.EIO) }
            }
            return nil
        }
        state.jobs[index].status = "rendering"
        try lock.save(state)
        return state.jobs[index]
    }

    private static func recover(_ workspace: String) throws {
        let lock = try WorkspaceLock(workspace)
        var state = try lock.load()
        guard state.jobs.contains(where: { active.contains($0.status) }) else { return }
        for index in state.jobs.indices where active.contains(state.jobs[index].status) {
            let job = state.jobs[index]
            if job.status == "cancelling" {
                state.jobs[index].status = "cancelled"
                continue
            }
            state.jobs[index].status = "failed"
            state.jobs[index].error = "Export worker stopped before it finished. Retry this job."
            guard job.status == "publishing" else { continue }
            if let splitPaths = job.carouselSplitOutputs, !splitPaths.isEmpty {
                let primary = URL(fileURLWithPath: job.publicationDestination ?? splitPaths[0])
                let splitURLs = splitPaths.map { URL(fileURLWithPath: $0) }
                let primaryBytes = job.metadata?["primaryBytes"].flatMap { Int64($0) }
                let allPresent = splitURLs.allSatisfy { UnifyObservedFile.regularFile(at: $0).map { $0.size > 0 } ?? false }
                if let identity = job.stagedIdentity,
                   ExportPublication.matches(identity, at: primary, size: primaryBytes),
                   allPresent {
                    state.jobs[index].status = "done"
                    state.jobs[index].error = nil
                    clearSpacePause(for: job, in: &state, at: index)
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
                    state.jobs[index].error = "Export worker stopped during carousel split publication. "
                        + "The split outputs could not be confirmed (found: \(listed)). Check before retrying."
                }
                continue
            }
            let destination = URL(fileURLWithPath: job.publicationDestination ?? job.output)
            let bytes = job.metadata?["actualBytes"].flatMap { Int64($0) }
            if let identity = job.stagedIdentity, ExportPublication.matches(identity, at: destination, size: bytes) {
                state.jobs[index].status = "done"
                state.jobs[index].error = nil
                clearSpacePause(for: job, in: &state, at: index)
                continue
            }
            // A restarted worker cannot verify ownership of abandoned scratch or a different public file.
            switch UnifyDestination.check(destination) {
            case .missing: break
            default:
                state.jobs[index].error = "Export worker stopped during publication. "
                    + "The output could not be confirmed. Check \(destination.path) before retrying."
            }
        }
        try lock.save(state)
    }

    private static func encode(_ job: WorkspaceState.Job, at staged: URL, in staging: ExportStaging,
                               workspace: String) async -> Result<ExportRunner.Output, Error> {
        await withTaskGroup(of: Result<ExportRunner.Output, Error>.self) { tasks in
            tasks.addTask { await ExportRunner.result(for: job, at: staged, in: staging) }
            tasks.addTask {
                var observer = WorkspaceObserver()
                while !Task.isCancelled {
                    do {
                        if let state = try observer.changedState(workspace),
                           state.jobs.first(where: { $0.id == job.id })?.status != "rendering" { break }
                        try await Task.sleep(for: .milliseconds(180))
                    } catch is CancellationError { break }
                    catch { return .failure(error) }
                }
                return .failure(CancellationError())
            }
            let result = await tasks.next() ?? .failure(CancellationError())
            tasks.cancelAll()
            // Cancellation can wake the observer just before the writer reports a full disk.
            if case .failure = result,
               case let .failure(error)? = await tasks.next(), ExportFailure.isDiskFull(error) {
                return .failure(error)
            }
            return result
        }
    }

    private static func runCarouselSplitJob(_ job: WorkspaceState.Job, outputs: [URL],
                                            workspace: String) async throws {
        let primary = outputs[0]
        let staging: ExportStaging
        do {
            staging = try ExportStaging(beside: primary, prefix: ".lutty-job-")
        } catch {
            _ = try beginPublication(job, result: .failure(error), to: primary,
                                     writing: ExportFailure.Storage(destination: primary).scratchParent,
                                     workspace: workspace)
            return
        }
        defer { staging.finish() }
        let stagedResult: Result<ExportRunner.StagedSplitOutput, Error> = await withTaskGroup(of: Result<ExportRunner.StagedSplitOutput, Error>.self) { tasks in
            tasks.addTask { await ExportRunner.stageCarouselSplit(for: job, outputs: outputs, in: staging) }
            tasks.addTask {
                var observer = WorkspaceObserver()
                while !Task.isCancelled {
                    do {
                        if let state = try observer.changedState(workspace),
                           state.jobs.first(where: { $0.id == job.id })?.status != "rendering" { break }
                        try await Task.sleep(for: .milliseconds(180))
                    } catch is CancellationError { break }
                    catch { return .failure(error) }
                }
                return .failure(CancellationError())
            }
            let first = await tasks.next() ?? .failure(CancellationError())
            tasks.cancelAll()
            if case .failure = first,
               case let .failure(error)? = await tasks.next(), ExportFailure.isDiskFull(error) {
                return .failure(error)
            }
            return first
        }
        let outputResult = stagedResult.map(\.output)
        let stagedPrimary = (try? stagedResult.get())?.staged.slides.first?.stagedURL ?? staging.url
        guard let output = try beginPublication(job, result: outputResult, to: primary,
                                                writing: stagedPrimary, workspace: workspace),
              case let .success(stagedSplit) = stagedResult
        else { return }
        let publication = Result {
            try ProductionExport.publishCarouselSplit(staged: stagedSplit.staged, to: outputs)
        }
        try finishCarouselSplitPublication(job, output: output, publication: publication,
                                           outputs: outputs, workspace: workspace)
    }

    private static func finishCarouselSplitPublication(
        _ job: WorkspaceState.Job,
        output: ExportRunner.Output,
        publication: Result<ProductionExport.PublishedCarouselSplit, Error>,
        outputs: [URL],
        workspace: String
    ) throws {
        let primary = outputs[0]
        let lock = try WorkspaceLock(workspace)
        var state = try lock.load()
        guard let index = state.jobs.firstIndex(where: { $0.id == job.id && $0.status == "publishing" }),
              state.jobs[index].stagedIdentity == ExportPublication.receipt(for: output.identity),
              state.jobs[index].publicationDestination == primary.path else { return }
        switch publication {
        case let .success(published):
            if let firstSlide = published.slides.first {
                let receipt = ExportPublication.receipt(for: firstSlide.identity)
                let allPresent = outputs.allSatisfy { UnifyObservedFile.regularFile(at: $0).map { $0.size > 0 } ?? false }
                if allPresent, ExportPublication.matches(receipt, at: primary) {
                    state.jobs[index].stagedIdentity = receipt
                    state.jobs[index].status = "done"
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
        try lock.save(state)
    }

    private static func beginPublication(_ job: WorkspaceState.Job, result: Result<ExportRunner.Output, Error>,
                                         to destination: URL, writing attemptedFile: URL,
                                         workspace: String) throws -> ExportRunner.Output? {
        let lock = try WorkspaceLock(workspace)
        var state = try lock.load()
        guard let index = state.jobs.firstIndex(where: { $0.id == job.id }) else { return nil }
        switch state.jobs[index].status {
        case "cancelling":
            if case let .failure(error) = result, ExportFailure.isDiskFull(error) {
                fail(at: index, in: &state, error: error, writing: attemptedFile)
            } else {
                state.jobs[index].status = "cancelled"
            }
        case "rendering":
            switch result {
            case let .success(output):
                state.jobs[index].metadata = output.metadata
                state.jobs[index].stagedIdentity = ExportPublication.receipt(for: output.identity)
                state.jobs[index].publicationDestination = destination.path
                state.jobs[index].status = "publishing"
                if state.jobs[index].spaceRetryVolumes?.isEmpty == false {
                    let scratch = ExportFailure.volume(for: attemptedFile)
                    if scratch != ExportFailure.volume(for: destination),
                       state.jobs[index].spaceRetryVolumes?.remove(scratch) != nil {
                        state.pausedExportVolumes?.remove(scratch)
                    }
                }
                try lock.save(state)
                return output
            case let .failure(error):
                fail(at: index, in: &state, error: error, writing: attemptedFile)
            }
        default: return nil
        }
        try lock.save(state)
        return nil
    }

    private static func finishPublication(_ job: WorkspaceState.Job, output: ExportRunner.Output,
                                          publication: Result<UnifyFileIdentity, Error>, at destination: URL,
                                          workspace: String) throws {
        // The publishing transition commits the job to its final write. An exclusive copy can take
        // time, so release the workspace lock during that write and reload before recording its result.
        let lock = try WorkspaceLock(workspace)
        var state = try lock.load()
        guard let index = state.jobs.firstIndex(where: { $0.id == job.id && $0.status == "publishing" }),
              state.jobs[index].stagedIdentity == ExportPublication.receipt(for: output.identity),
              state.jobs[index].publicationDestination == destination.path else { return }
        switch publication {
        case let .success(identity):
            let receipt = ExportPublication.receipt(for: identity)
            if ExportPublication.matches(receipt, at: destination) {
                state.jobs[index].stagedIdentity = receipt
                state.jobs[index].status = "done"
                clearSpacePause(for: job, in: &state, at: index)
            } else {
                fail(at: index, in: &state, error: ExportPublication.error(ESTALE, at: destination), writing: destination)
            }
        case let .failure(error):
            fail(at: index, in: &state, error: error, writing: destination)
        }
        try lock.save(state)
    }

    private static func fail(at index: Int, in state: inout WorkspaceState, error: Error, writing file: URL) {
        state.jobs[index].status = "failed"
        state.jobs[index].error = error.localizedDescription
        if let volume = ExportFailure.diskFullVolume(error, writing: file) {
            if case let .failed(message) = UnifyInterruption.classify(error, cancelRequested: false, destination: file) {
                state.jobs[index].error = message
            }
            var paused = state.pausedExportVolumes ?? []
            paused.insert(volume)
            state.pausedExportVolumes = paused
        }
    }

    private static func clearSpacePause(for job: WorkspaceState.Job, in state: inout WorkspaceState, at index: Int) {
        if let volumes = state.jobs[index].spaceRetryVolumes {
            let storage = ExportFailure.Storage(destination: URL(fileURLWithPath: job.output))
            state.pausedExportVolumes?.subtract(storage.pauses(in: volumes))
            state.jobs[index].spaceRetryVolumes = nil
        }
    }

    private static func isPaused(_ job: WorkspaceState.Job, in state: WorkspaceState) -> Bool {
        guard let paused = state.pausedExportVolumes, !paused.isEmpty else { return false }
        let storage = ExportFailure.Storage(destination: URL(fileURLWithPath: job.output))
        return storage.isPaused(in: paused, retrying: job.spaceRetryVolumes ?? [])
    }

    static func wait(_ workspace: String, ids: [String], seconds: Double?) async throws -> [WorkspaceState.Job] {
        let clock = ContinuousClock()
        let deadline = seconds.map { clock.now.advanced(by: .seconds($0)) }
        var idleSince: ContinuousClock.Instant?
        let requested = Set(ids)
        var restarted = false
        var observer = WorkspaceObserver()
        // Synchronous enqueue already kicked the worker. A standalone wait also
        // wakes an orphaned queue, including when its timeout is zero.
        var wakeOnFirstRead = seconds != nil
        var jobs: [WorkspaceState.Job] = []
        while true {
            if let state = try observer.changedState(workspace) {
                var jobsByID: [String: WorkspaceState.Job] = [:]
                for job in state.jobs where requested.contains(job.id) {
                    jobsByID[job.id] = job
                    if jobsByID.count == requested.count { break }
                }
                jobs = try ids.map { id in
                    guard let job = jobsByID[id] else {
                        throw CLIError.failed("E_EXPORT", "Unknown export job \(id).")
                    }
                    return job
                }
                let retrying = state.jobs.reduce(into: Set<String>()) { volumes, job in
                    guard job.status == "waiting" || job.status == "rendering" || job.status == "publishing",
                          let retry = job.spaceRetryVolumes, !retry.isEmpty, !isPaused(job, in: state) else { return }
                    volumes.formUnion(retry)
                }
                let blocked = (state.pausedExportVolumes ?? []).subtracting(retrying)
                if jobs.allSatisfy({ job in
                    if terminal.contains(job.status) { return true }
                    guard job.status == "waiting", !blocked.isEmpty else { return false }
                    let storage = ExportFailure.Storage(destination: URL(fileURLWithPath: job.output))
                    return storage.isPaused(in: blocked, retrying: job.spaceRetryVolumes ?? [])
                }) {
                    return jobs
                }
            }
            if wakeOnFirstRead {
                try kick(workspace)
                wakeOnFirstRead = false
            }
            if let deadline, ContinuousClock.now >= deadline { return jobs }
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
            let nextPoll = clock.now.advanced(by: .milliseconds(50))
            try await clock.sleep(until: deadline.map { min($0, nextPoll) } ?? nextPoll)
        }
    }

    // WorkspaceLock atomically replaces the published file. Measure and read the same open
    // snapshot, so a concurrent save cannot tie a decoded state to another file's revision.
    private struct WorkspaceObserver {
        private struct Revision: Equatable {
            let device: dev_t
            let inode: ino_t
            let seconds: Int
            let nanoseconds: Int
        }
        private var previous: Revision?

        mutating func changedState(_ path: String) throws -> WorkspaceState? {
            let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else {
                if errno == ENOENT { throw CLIError.failed("E_WORKSPACE", "Initialize the workspace first.") }
                throw CLIError.failed("E_WORKSPACE", "Could not open the workspace state.")
            }
            let snapshot = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                throw CLIError.failed("E_WORKSPACE", "Could not read the workspace state.")
            }
            let revision = Revision(device: info.st_dev, inode: info.st_ino, seconds: info.st_ctimespec.tv_sec,
                                    nanoseconds: info.st_ctimespec.tv_nsec)
            guard previous != revision else { return nil }
            let value = try WorkspaceLock.decodeSnapshot(snapshot.readToEnd() ?? Data())
            previous = revision
            return value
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
        retried.error = nil
        retried.metadata = nil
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
