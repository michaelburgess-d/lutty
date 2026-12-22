import Darwin
import Foundation
import LuttyCore
import LuttyFoundation

public enum GopassCredential {
    public static let entries = ["lutty/openrouter-api-key", "openrouter/api-key"]

    public static func read() async throws -> String {
        let locations = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin"]
        let paths = locations.map { URL(fileURLWithPath: $0).appending(path: "gopass") }
        guard let executable = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw Failure.unavailable
        }
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (locations + ["/bin", "/usr/sbin", "/sbin"]).joined(separator: ":")
        environment["GOPASS_GPG_OPTS"] = "--batch --no-tty --pinentry-mode loopback"
        environment["LC_ALL"] = "C"
        return try await read(executable: executable, environment: environment, timeout: .seconds(12))
    }

    static func read(executable: URL, environment: [String: String], timeout: Duration) async throws -> String {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        for entry in entries {
            let lookup = Lookup()
            let reply = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    DispatchQueue.global(qos: .utility).async {
                        continuation.resume(with: Result {
                            try lookup.read(executable, entry: entry, environment: environment, until: deadline)
                        })
                    }
                }
            } onCancel: {
                lookup.cancel()
            }
            try Task.checkCancellation()
            if let reply { return reply }
        }
        throw Failure.missing
    }

    public enum Failure: LocalizedError, Equatable {
        case unavailable, missing, unlock, invalid, timeout

        public var errorDescription: String? {
            switch self {
            case .unavailable: "Lutty couldn’t start gopass. Check that it’s installed with Homebrew or MacPorts, then try again."
            case .missing: "gopass has no OpenRouter key. Save one as lutty/openrouter-api-key, then try again."
            case .unlock: "gopass couldn’t read the key. Unlock your password store in Terminal, then try again."
            case .invalid: "What gopass holds isn’t an OpenRouter key."
            case .timeout: "gopass took too long to answer. Unlock your password store in Terminal, then try again."
            }
        }
    }

    private final class Lookup: @unchecked Sendable {
        private let process = Process()
        private let lock = NSLock()
        private var cancelled = false

        func cancel() {
            lock.withLock { cancelled = true }
        }

        func read(_ executable: URL, entry: String, environment: [String: String],
                  until deadline: ContinuousClock.Instant) throws -> String? {
            let stdout = Pipe()
            let stderr = Pipe()
            let streams = [stdout, stderr]
            process.executableURL = executable
            process.arguments = ["show", "--password", "--nofuzzysearch", "--nosync", entry]
            process.environment = environment
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = stdout
            process.standardError = stderr

            var descriptors = try streams.map { pipe in
                let fd = pipe.fileHandleForReading.fileDescriptor
                guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.unavailable }
                return pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            }
            try check(deadline)
            do { try process.run() }
            catch { throw Failure.unavailable }
            for pipe in streams { try? pipe.fileHandleForWriting.close() }
            defer {
                for pipe in streams { try? pipe.fileHandleForReading.close() }
                stopProcess()
            }

            var buffers = [Data(), Data()]
            var chunk = [UInt8](repeating: 0, count: 512)
            let limits = [1026, 4096]
            while descriptors.contains(where: { $0.fd >= 0 }) || process.isRunning {
                try check(deadline)
                let ready = descriptors.withUnsafeMutableBufferPointer {
                    poll($0.baseAddress, nfds_t($0.count), 40)
                }
                if ready < 0 && errno != EINTR { throw Failure.unlock }
                if ready <= 0 { continue }
                for index in descriptors.indices where descriptors[index].revents != 0 {
                    let count = chunk.withUnsafeMutableBytes {
                        Darwin.read(descriptors[index].fd, $0.baseAddress, $0.count)
                    }
                    if count > 0 {
                        let capacity = limits[index] - buffers[index].count
                        if index == 0, count > capacity { throw Failure.invalid }
                        buffers[index].append(contentsOf: chunk.prefix(min(capacity, count)))
                    } else if count == 0 {
                        descriptors[index].fd = -1
                    } else if errno != EAGAIN && errno != EINTR {
                        throw Failure.unlock
                    }
                }
            }
            process.waitUntilExit()
            try check(deadline)
            guard process.terminationStatus == 0 else {
                let diagnostic = String(decoding: buffers[1], as: UTF8.self)
                if diagnostic.contains("is not in the password store") { return nil }
                throw Failure.unlock
            }
            guard let password = String(data: buffers[0], encoding: .utf8) else { throw Failure.invalid }
            let key = password.trimmingCharacters(in: .newlines)
            guard !key.isEmpty, key.utf8.count <= 1024,
                  key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.invalid }
            return key
        }

        private func check(_ deadline: ContinuousClock.Instant) throws {
            if lock.withLock({ cancelled }) { throw CancellationError() }
            guard .now < deadline else { throw Failure.timeout }
        }

        private func stopProcess() {
            guard process.isRunning else { return }
            process.terminate()
            for _ in 0..<5 where process.isRunning { Thread.sleep(forTimeInterval: 0.02) }
            if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
    }
}
