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
            let directory = stagingDirectory(job)
            let staged = directory.appending(path: URL(fileURLWithPath: job.output).lastPathComponent)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            } catch {
                try complete(job, staged: staged, result: .failure(error), workspace: workspace)
                continue
            }
            defer { try? FileManager.default.removeItem(at: directory) }
            let result = await encode(job, at: staged, workspace: workspace)
            try complete(job, staged: staged, result: result, workspace: workspace)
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
            } else if job.status == "publishing", let identity = job.stagedIdentity,
                      fileIdentity(URL(fileURLWithPath: job.output)) == identity {
                state.jobs[index].status = "done"
            } else {
                state.jobs[index].status = "failed"
                state.jobs[index].error = "Export worker stopped before it finished. Retry this job."
            }
            try? FileManager.default.removeItem(at: stagingDirectory(job))
        }
        try lock.save(state)
    }

    private static func encode(_ job: WorkspaceState.Job, at staged: URL, workspace: String) async -> Result<[String: String], Error> {
        await withTaskGroup(of: Result<[String: String], Error>.self) { tasks in
            tasks.addTask { await ExportRunner.result(for: job, at: staged) }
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
            return result
        }
    }

    private static func complete(_ job: WorkspaceState.Job, staged: URL, result: Result<[String: String], Error>,
                                 workspace: String) throws {
        let lock = try WorkspaceLock(workspace)
        var state = try lock.load()
        guard let index = state.jobs.firstIndex(where: { $0.id == job.id }), active.contains(state.jobs[index].status) else { return }
        if state.jobs[index].status == "cancelling" {
            state.jobs[index].status = "cancelled"
        } else {
            do {
                state.jobs[index].metadata = try result.get()
                state.jobs[index].stagedIdentity = fileIdentity(staged)
                state.jobs[index].status = "publishing"
                try lock.save(state)
                try publish(staged, to: URL(fileURLWithPath: job.output))
                state.jobs[index].status = "done"
            } catch {
                if let identity = state.jobs[index].stagedIdentity,
                   fileIdentity(URL(fileURLWithPath: job.output)) == identity {
                    state.jobs[index].status = "done"
                } else {
                    state.jobs[index].status = "failed"
                    state.jobs[index].error = error.localizedDescription
                    if ExportFailure.isDiskFull(error) {
                        var paused = state.pausedExportVolumes ?? []
                        paused.insert(volume(job))
                        state.pausedExportVolumes = paused
                    }
                }
            }
        }
        try lock.save(state)
    }

    private static func volume(_ job: WorkspaceState.Job) -> String {
        ExportFailure.volume(for: URL(fileURLWithPath: job.output))
    }

    private static func isPaused(_ job: WorkspaceState.Job, in state: WorkspaceState) -> Bool {
        guard let paused = state.pausedExportVolumes, !paused.isEmpty else { return false }
        return paused.contains(volume(job))
    }

    private static func stagingDirectory(_ job: WorkspaceState.Job) -> URL {
        // Job IDs are UUIDs assigned before claiming. Normalize loaded values to
        // ensure staging paths always remain within the destination's parent.
        let id = UUID(uuidString: job.id)?.uuidString ?? "invalid"
        return URL(fileURLWithPath: job.output).deletingLastPathComponent().appending(path: ".lutty-job-\(id)", directoryHint: .isDirectory)
    }

    private static func fileIdentity(_ url: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let volume = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else { return nil }
        return "\(volume):\(inode)"
    }

    private static func publish(_ staged: URL, to destination: URL) throws {
        let result = staged.withUnsafeFileSystemRepresentation { from in
            destination.withUnsafeFileSystemRepresentation { to in renamex_np(from, to, UInt32(RENAME_EXCL)) }
        }
        if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    static func wait(_ workspace: String, ids: [String], seconds: Double?) async throws -> [WorkspaceState.Job] {
        let deadline = seconds.map { ContinuousClock.now.advanced(by: .seconds($0)) }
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
                if jobs.allSatisfy({ terminal.contains($0.status) || ($0.status == "waiting" && isPaused($0, in: state)) }) {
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
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    // WorkspaceLock saves by atomic replacement. Only decode after the file has changed.
    private struct WorkspaceObserver {
        private struct Revision: Equatable {
            let inode: ino_t
            let seconds: Int
            let nanoseconds: Int
        }
        private var previous: Revision?

        mutating func changedState(_ path: String) throws -> WorkspaceState? {
            var info = stat()
            guard stat(path, &info) == 0 else { return try WorkspaceLock(path).load() }
            let revision = Revision(inode: info.st_ino, seconds: info.st_ctimespec.tv_sec,
                                    nanoseconds: info.st_ctimespec.tv_nsec)
            guard previous != revision else { return nil }
            let value = try WorkspaceLock(path).load()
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
        let original = URL(fileURLWithPath: job.output)
        var names = ExportNames(jobs: state.jobs)
        retried.output = names.allocate(original).path
        state.pausedExportVolumes?.remove(volume(job))
        state.jobs.append(retried)
        return retried
    }
}


extension ExportNames {
    init(jobs: [WorkspaceState.Job]) {
        let active = jobs.filter { ["waiting", "rendering", "cancelling", "publishing"].contains($0.status) }
        self.init(reserving: active.map { URL(fileURLWithPath: $0.output) })
    }
}
