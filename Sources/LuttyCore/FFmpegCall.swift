import Darwin
import Foundation

/// Start a local tool with literal arguments, drain both pipes and bound their retained data.
final class FFmpegCall: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var cancelled = false
    private var started = false
    private var exited = false

    static func run(_ executable: URL, arguments: [String], title: String) async throws -> Data {
        let call = FFmpegCall()
        let output: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        try call.perform(executable, arguments: arguments, title: title)
                    })
                }
            }
        } onCancel: {
            call.cancel()
        }
        try Task.checkCancellation()
        return output
    }

    private func perform(_ executable: URL, arguments: [String], title: String) throws -> Data {
        let standardOutput = Pipe()
        let standardError = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = standardOutput
        process.standardError = standardError
        do {
            try lock.withLock {
                guard !cancelled else { throw CancellationError() }
                try process.run()
                started = true
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LuttyError.message("Could not start the configured FFmpeg tool.")
        }

        let output = PipeReader(standardOutput.fileHandleForReading, limit: 2 * 1024 * 1024)
        let diagnostics = PipeReader(standardError.fileHandleForReading, limit: 16 * 1024)
        process.waitUntilExit()
        let cancelled = lock.withLock {
            exited = true
            return self.cancelled
        }
        let (data, truncated) = output.wait()
        let (errorData, _) = diagnostics.wait()
        if cancelled { throw CancellationError() }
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
        guard !truncated else { throw LuttyError.message("FFmpeg's stream report exceeds the supported size.") }
        return data
    }

    private func cancel() {
        let child = lock.withLock {
            cancelled = true
            guard started, !exited, process.isRunning else { return pid_t(0) }
            let child = process.processIdentifier
            _ = kill(child, SIGTERM)
            return child
        }
        guard child > 0 else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { [self] in
            lock.withLock {
                if !exited && process.isRunning { _ = kill(child, SIGKILL) }
            }
        }
    }
}

private final class PipeReader: @unchecked Sendable {
    private let lock = NSLock()
    private let finished = DispatchGroup()
    private var result = (Data(), false)

    init(_ handle: FileHandle, limit: Int) {
        finished.enter()
        DispatchQueue.global(qos: .utility).async { [self] in
            var captured = Data()
            var truncated = false
            while let data = try? handle.read(upToCount: 8192), !data.isEmpty {
                let remaining = limit - captured.count
                if data.count > remaining { truncated = true }
                captured.append(data.prefix(remaining))
            }
            lock.withLock { result = (captured, truncated) }
            try? handle.close()
            finished.leave()
        }
    }

    func wait() -> (Data, Bool) {
        finished.wait()
        return lock.withLock { result }
    }
}
