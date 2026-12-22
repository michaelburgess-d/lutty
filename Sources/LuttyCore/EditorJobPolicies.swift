import Foundation

/// Whether a draft that finishes rendering may start playing. Asking for a draft records the job that will play
/// when it is ready; pausing or leaving the tab withdraws that intent, so a draft that finishes afterwards is
/// ready but stays paused until the user plays it.
public struct PendingAutoplay: Equatable, Sendable {
    public private(set) var job: UUID?

    public init() {}

    /// The user asked for `job` to play when it is ready.
    public mutating func request(_ job: UUID) { self.job = job }

    /// The user paused or left: no pending job plays on its own.
    public mutating func withdraw() { job = nil }

    /// Whether the finished `job` should start playing. The intent is used once.
    public mutating func consume(_ job: UUID) -> Bool {
        guard self.job == job else { return false }
        self.job = nil
        return true
    }
}

/// Which finished export rows the export queue keeps. Rows are in queue order, oldest first. Active rows always
/// stay. A failed row that left something at a destination is the only record of that location until the user
/// deals with it, so those rows have their own allowance and are never pushed out by ordinary finished rows.
public enum ExportHistoryRetention {
    public struct Row: Equatable, Sendable {
        public var active: Bool
        /// A failed export left a file the user should check.
        public var leftFile: Bool

        public init(active: Bool, leftFile: Bool = false) {
            self.active = active
            self.leftFile = leftFile
        }
    }

    public static let finishedLimit = 40
    public static let leftFileLimit = 40

    /// The indices to keep, in order: every active row, the newest `finishedLimit` other finished rows and the
    /// newest `leftFileLimit` rows that left a file.
    public static func retained(_ rows: [Row], finishedLimit: Int = finishedLimit,
                                leftFileLimit: Int = leftFileLimit) -> [Int] {
        var finished = 0
        var leftFiles = 0
        var kept: [Int] = []
        for index in rows.indices.reversed() {
            let row = rows[index]
            if row.active {
                kept.append(index)
            } else if row.leftFile {
                leftFiles += 1
                if leftFiles <= leftFileLimit { kept.append(index) }
            } else {
                finished += 1
                if finished <= finishedLimit { kept.append(index) }
            }
        }
        return kept.reversed()
    }
}

/// One shared load at a time, reused by every caller while it runs and after it succeeds. A failed load is not
/// kept, so the next request reads again; a load that a reset has already replaced is left alone.
@MainActor
public final class SharedAsyncLoad<Value: Sendable> {
    private var task: Task<Value, Error>?
    /// The current load has succeeded.
    public private(set) var isFinished = false

    public init() {}

    /// A load is running or has succeeded.
    public var isLoaded: Bool { task != nil }

    public func value(_ load: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try await finish(task ?? begin(load))
    }

    /// Starts the load without waiting for it, unless one is running or has succeeded.
    public func prepare(_ load: @escaping @Sendable () async throws -> Value) {
        guard task == nil else { return }
        let request = begin(load)
        Task { _ = try? await finish(request) }
    }

    private func begin(_ load: @escaping @Sendable () async throws -> Value) -> Task<Value, Error> {
        let request = Task { try await load() }
        task = request
        isFinished = false
        return request
    }

    private func finish(_ request: Task<Value, Error>) async throws -> Value {
        do {
            let value = try await request.value
            if task == request { isFinished = true }
            return value
        } catch {
            if task == request { task = nil }
            throw error
        }
    }

    /// Forget the current load, cancelling it if it is still running.
    public func reset() {
        task?.cancel()
        task = nil
        isFinished = false
    }
}

/// Redraws after a failed GPU frame. Only the latest submitted frame is redrawn, and a frame that keeps failing
/// is retried a bounded number of times rather than polled. A new request or a completed frame starts afresh.
public struct RenderFailureRetries: Equatable, Sendable {
    public static let limit = 2
    public private(set) var failures = 0

    public init() {}

    /// A different frame was requested.
    public mutating func requested() { failures = 0 }

    /// A frame reached the GPU successfully.
    public mutating func completed() { failures = 0 }

    /// A frame failed on the GPU. Returns whether to invalidate it and draw again. A failure of a frame that a
    /// newer submission has replaced changes nothing.
    public mutating func failed(isLatest: Bool) -> Bool {
        guard isLatest else { return false }
        failures += 1
        return failures <= Self.limit
    }
}
