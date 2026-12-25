#if os(macOS)
import Darwin
import Foundation
import os

/// Start a local tool with literal arguments, drain both pipes and bound their retained data.
package final class FFmpegCall: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private enum StopReason {
        case cancelled, timedOut

        var error: Error {
            switch self {
            case .cancelled: CancellationError()
            case .timedOut: LuttyError.message("The FFmpeg tool exceeded its deadline.")
            }
        }
    }

    private static let activeCalls = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: FFmpegCall]())

    private var stopReason: StopReason?
    private var started = false
    private var exited = false

    private var isRunningChild: Bool {
        lock.withLock { started && !exited && process.isRunning }
    }

    private static func register(_ call: FFmpegCall) {
        activeCalls.withLock { $0[ObjectIdentifier(call)] = call }
    }

    private static func unregister(_ call: FFmpegCall) {
        activeCalls.withLock { $0[ObjectIdentifier(call)] = nil }
    }

    /// Terminates any active FFmpeg child processes started by this process (SIGTERM, then SIGKILL
    /// after `gracePeriod`) so an abandoned attempt cannot keep writing during a retry or after exit.
    package static func terminateActiveCalls(gracePeriod: Duration = .milliseconds(300)) async {
        let calls = activeCalls.withLock { Array($0.values) }
        guard !calls.isEmpty else { return }
        for call in calls { call.stop(.cancelled) }
        let deadline = SuspendingClock.now + gracePeriod
        while calls.contains(where: \.isRunningChild) && SuspendingClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
        let remaining = calls.filter(\.isRunningChild)
        guard !remaining.isEmpty else { return }
        for call in remaining { call.forceKill() }
        let killDeadline = SuspendingClock.now + .milliseconds(150)
        while remaining.contains(where: \.isRunningChild) && SuspendingClock.now < killDeadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    package static func run(_ executable: URL, arguments: [String], title: String,
                    timeout: Duration? = nil, captureStandardError: Bool = false) async throws -> Data {
        let call = FFmpegCall()
        let deadline = timeout.map { duration in
            Task.detached {
                do {
                    try await Task.sleep(for: duration)
                    call.stop(.timedOut)
                } catch {}
            }
        }
        defer { deadline?.cancel() }
        let output: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        try call.perform(executable, arguments: arguments, title: title,
                                         captureStandardError: captureStandardError)
                    })
                }
            }
        } onCancel: {
            call.stop(.cancelled)
        }
        try Task.checkCancellation()
        return output
    }

    private func perform(_ executable: URL, arguments: [String], title: String,
                         captureStandardError: Bool) throws -> Data {
        let standardOutput = Pipe()
        let standardError = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = standardOutput
        process.standardError = standardError
        Self.register(self)
        defer { Self.unregister(self) }
        do {
            try lock.withLock {
                if stopReason == nil {
                    try process.run()
                    started = true
                }
            }
        } catch {
            throw LuttyError.message("Could not start the configured FFmpeg tool.")
        }

        if !started, let reason = lock.withLock({ stopReason }) { throw reason.error }
        let stopped: @Sendable () -> Bool = { self.lock.withLock { self.stopReason != nil } }
        let output = PipeReader(standardOutput.fileHandleForReading, limit: 2 * 1024 * 1024, stopped: stopped)
        let diagnostics = PipeReader(standardError.fileHandleForReading, limit: 16 * 1024,
                                     retainTail: captureStandardError, stopped: stopped)
        process.waitUntilExit()
        lock.withLock { exited = true }
        let (data, truncated) = output.wait()
        let (errorData, _) = diagnostics.wait()
        if let reason = lock.withLock({ stopReason }) { throw reason.error }
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errorData, as: UTF8.self)
            if message.localizedCaseInsensitiveContains("no space left on device") {
                throw POSIXError(.ENOSPC)
            }
            if message.localizedCaseInsensitiveContains("disk quota exceeded") {
                throw POSIXError(.EDQUOT)
            }
            let explanation = message.split(whereSeparator: \.isNewline)
                .last.map { ": " + String($0.prefix(240)) } ?? "."
            throw LuttyError.message("FFmpeg could not \(title)\(explanation)")
        }
        if captureStandardError { return errorData }
        guard !truncated else { throw LuttyError.message("FFmpeg's stream report exceeds the supported size.") }
        return data
    }

    private func stop(_ reason: StopReason) {
        let child = lock.withLock {
            guard stopReason == nil else { return pid_t(0) }
            stopReason = reason
            guard started, !exited, process.isRunning else { return pid_t(0) }
            let child = process.processIdentifier
            guard child > 0 else { return pid_t(0) }
            _ = kill(child, SIGTERM)
            return child
        }
        guard child > 0 else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { [self] in
            forceKill()
        }
    }

    private func forceKill() {
        lock.withLock {
            guard started, !exited, process.isRunning else { return }
            let child = process.processIdentifier
            guard child > 0 else { return }
            _ = kill(child, SIGKILL)
        }
    }
}

private final class PipeReader: @unchecked Sendable {
    private let lock = NSLock()
    private let finished = DispatchGroup()
    private var result = (Data(), false)

    init(_ handle: FileHandle, limit: Int, retainTail: Bool = false, stopped: @escaping @Sendable () -> Bool) {
        finished.enter()
        DispatchQueue.global(qos: .utility).async { [self] in
            var captured = Data()
            var truncated = false
            defer {
                lock.withLock { result = (captured, truncated) }
                try? handle.close()
                finished.leave()
            }
            let descriptor = handle.fileDescriptor
            let flags = fcntl(descriptor, F_GETFL)
            guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) >= 0 else { return }
            var bytes = [UInt8](repeating: 0, count: 8192)
            var pending = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            while !stopped() {
                let ready = poll(&pending, 1, 50)
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                guard ready > 0 else { return }
                let count = bytes.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
                if count < 0, errno == EINTR || errno == EAGAIN { continue }
                guard count > 0 else { return }
                let remaining = limit - captured.count
                if count > remaining { truncated = true }
                if retainTail {
                    captured.append(contentsOf: bytes.prefix(count))
                    if captured.count > limit { captured.removeFirst(captured.count - limit) }
                } else {
                    captured.append(contentsOf: bytes.prefix(min(count, remaining)))
                }
            }
        }
    }

    func wait() -> (Data, Bool) {
        finished.wait()
        return lock.withLock { result }
    }
}
#else
import Foundation

/// iOS can't start other programs, so everything that needs FFmpeg says so.
package final class FFmpegCall: Sendable {
    package static func run(_ executable: URL, arguments: [String], title: String,
                    timeout: Duration? = nil, captureStandardError: Bool = false) async throws -> Data {
        throw LuttyError.message("FFmpeg isn't available on this device.")
    }
}
#endif
