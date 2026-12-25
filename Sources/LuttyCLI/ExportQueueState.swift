import Darwin
import Foundation
import LuttyCore
import LuttyFoundation
import os

/// The part of the workspace that the export worker changes.
struct ExportQueueState {
    private(set) var jobs: [WorkspaceState.Job]
    var pausedExportVolumes: Set<String>?
    var lastExport: QuickExportConfiguration?
    private(set) var changedJobs: Set<Int> = []

    init(jobs: [WorkspaceState.Job], pausedExportVolumes: Set<String>?, lastExport: QuickExportConfiguration? = nil) {
        self.jobs = jobs
        self.pausedExportVolumes = pausedExportVolumes
        self.lastExport = lastExport
    }

    subscript(index: Int) -> WorkspaceState.Job {
        get { jobs[index] }
        set {
            jobs[index] = newValue
            changedJobs.insert(index)
        }
    }

    mutating func didSave() { changedJobs = [] }
}

/// The worker's access to the workspace file. A batch saves twice per job, so between saves this keeps the decoded
/// state and the encoded jobs, and reads the file again only after another process has replaced it.
final class ExportQueueStore {
    let workspace: String
    private(set) var revision: WorkspaceRevision?
    private let lease: Int32
    /// Everything but the jobs, which `queue` holds.
    private var state = WorkspaceState()
    private var queue = ExportQueueState(jobs: [], pausedExportVolumes: nil)
    private var frame: JSONArrayFrame?
    private var encodedJobs: [Data] = []

    init(workspace: String, lease: Int32) {
        self.workspace = workspace
        self.lease = lease
    }

    /// Applies `change` under the workspace lock. Unless it returns a value, the same save claims the next job, and an
    /// empty queue releases the worker lease.
    func update<Value>(
        _ change: (inout ExportQueueState) throws -> Value?
    ) throws -> (value: Value?, next: WorkspaceState.Job?) {
        let lock = try WorkspaceLock(workspace)
        return try withExtendedLifetime(lock) {
            try load(lock.url)
            let value = try change(&queue)
            let next = value == nil ? claim() : nil
            if !queue.changedJobs.isEmpty || state.lastExport != queue.lastExport { try save(with: lock) }
            if value == nil, next == nil {
                // An enqueue that saves after this empty check must see an idle worker.
                guard flock(lease, LOCK_UN) == 0 else { throw POSIXError(.EIO) }
            }
            return (value, next)
        }
    }

    private func claim() -> WorkspaceState.Job? {
        guard let index = queue.jobs.firstIndex(where: {
            $0.status == "waiting" && !ExportQueue.isPaused(
                output: $0.output, retrying: $0.spaceRetryVolumes, volumes: queue.pausedExportVolumes)
        }) else { return nil }
        queue[index].status = "rendering"
        return queue[index]
    }

    private func load(_ url: URL) throws {
        let (file, current) = try WorkspaceRevision.open(url.path)
        guard revision != current else { return }
        state = try WorkspaceLock.decodeSnapshot(file.readToEnd() ?? Data())
        if let copies = state.virtualCopies {
            for (path, copy) in copies { VirtualCopyNames.set(copy.name, for: path) }
        }
        queue = ExportQueueState(
            jobs: state.jobs,
            pausedExportVolumes: state.pausedExportVolumes,
            lastExport: state.lastExport
        )
        state.jobs = []
        frame = nil
        encodedJobs = []
        revision = current
    }

    private func save(with lock: WorkspaceLock) throws {
        // Until this save is complete, the state in memory does not match any file.
        revision = nil
        if frame == nil || state.pausedExportVolumes != queue.pausedExportVolumes || state.lastExport != queue.lastExport {
            state.pausedExportVolumes = queue.pausedExportVolumes
            state.lastExport = queue.lastExport
            var marked = state
            let marker = UUID().uuidString
            marked.jobs = [WorkspaceState.Job(id: marker, file: "", output: "", status: "")]
            frame = JSONArrayFrame(try WorkspaceLock.encodeSnapshot(marked), key: "jobs", marker: marker)
        }
        let encoder = JSONEncoder()
        if encodedJobs.count == queue.jobs.count {
            for index in queue.changedJobs { encodedJobs[index] = try encoder.encode(queue.jobs[index]) }
        } else {
            encodedJobs = try queue.jobs.map { try encoder.encode($0) }
        }
        if let frame {
            try lock.write(frame.filled(with: encodedJobs))
        } else {
            var complete = state
            complete.jobs = queue.jobs
            try lock.save(complete)
        }
        queue.didSave()
        revision = try WorkspaceRevision.open(lock.url.path).revision
    }
}

/// Identifies one published version of the workspace file, which every save replaces atomically.
struct WorkspaceRevision: Equatable {
    private let device: dev_t
    private let inode: ino_t
    private let seconds: Int
    private let nanoseconds: Int

    /// Measures and opens the same file, so a concurrent save cannot pair one version's contents with another's revision.
    static func open(_ path: String) throws -> (file: FileHandle, revision: WorkspaceRevision) {
        let descriptor = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { throw CLIError.failed("E_WORKSPACE", "Initialize the workspace first.") }
            throw CLIError.failed("E_WORKSPACE", "Could not open the workspace state.")
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw CLIError.failed("E_WORKSPACE", "Could not read the workspace state.")
        }
        return (file, WorkspaceRevision(device: info.st_dev, inode: info.st_ino, seconds: info.st_ctimespec.tv_sec,
                                        nanoseconds: info.st_ctimespec.tv_nsec))
    }
}

/// Follows the workspace file from another task or process, without its lock.
struct WorkspaceObserver {
    private var previous: WorkspaceRevision?

    init(after revision: WorkspaceRevision? = nil) { previous = revision }

    /// The file's contents, or nil if it has not been replaced since the last call.
    mutating func changedData(_ path: String) throws -> Data? {
        let (file, revision) = try WorkspaceRevision.open(path)
        guard previous != revision else { return nil }
        let data = try file.readToEnd() ?? Data()
        previous = revision
        return data
    }
}

/// The queue fields that observers need, so that following a long queue does not decode every recipe.
struct ExportQueueSnapshot: Decodable {
    struct Job: Decodable {
        let id: String
        let status: String
        let output: String
        let spaceRetryVolumes: Set<String>?
    }

    private struct Stored: Decodable {
        let version: Int
        let state: ExportQueueSnapshot
    }

    let jobs: [Job]
    let pausedExportVolumes: Set<String>?

    static func decode(_ data: Data) throws -> ExportQueueSnapshot {
        let stored = try JSONDecoder().decode(Stored.self, from: data)
        guard stored.version == 1 else { throw CLIError.failed("E_WORKSPACE", "Unsupported workspace version.") }
        return stored.state
    }
}

/// Wakes a waiting command when something in the workspace's folder is replaced. Saves replace the file, so watching
/// the file itself would miss them.
final class WorkspaceWatch: Sendable {
    private struct Signal {
        var isSet = false
        var waiter: CheckedContinuation<Void, Never>?
    }

    private let signal: OSAllocatedUnfairLock<Signal>
    private let source: any DispatchSourceFileSystemObject

    /// Returns nil where the folder can't be watched.
    init?(_ workspace: String) {
        let folder = URL(fileURLWithPath: workspace).resolvingSymlinksInPath().deletingLastPathComponent()
        let descriptor = open(folder.path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let signal = OSAllocatedUnfairLock(initialState: Signal())
        self.signal = signal
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: .write, queue: .global(qos: .userInitiated))
        source.setEventHandler { Self.wake(signal) }
        source.setCancelHandler { close(descriptor) }
        source.activate()
    }

    deinit { source.cancel() }

    private static func wake(_ signal: OSAllocatedUnfairLock<Signal>) {
        let waiter = signal.withLock { signal in
            defer { signal.waiter = nil }
            signal.isSet = signal.waiter == nil
            return signal.waiter
        }
        waiter?.resume()
    }

    /// Returns after a change, including one since the last call, or at `deadline`.
    func wait(until deadline: ContinuousClock.Instant) async throws {
        let signal = signal
        let timer = Task {
            try await ContinuousClock().sleep(until: deadline)
            Self.wake(signal)
        }
        defer { timer.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let isReady = signal.withLock { signal in
                    if signal.isSet {
                        signal.isSet = false
                        return true
                    }
                    signal.waiter = continuation
                    return false
                }
                if isReady { continuation.resume() }
            }
        } onCancel: {
            Self.wake(signal)
        }
        try Task.checkCancellation()
    }
}
