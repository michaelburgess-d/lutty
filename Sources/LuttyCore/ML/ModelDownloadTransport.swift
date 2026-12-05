import Darwin
import Foundation
import os

package enum ModelHostPolicy {
    package static func isAllowedInitialURL(_ url: URL) -> Bool {
        guard let host = normalizedHTTPSHost(for: url) else { return false }
        return host == "huggingface.co"
    }

    package static func isAllowedRedirectURL(_ url: URL) -> Bool {
        guard let host = normalizedHTTPSHost(for: url) else { return false }
        if host == "huggingface.co" { return true }
        return host.hasSuffix(".hf.co")
            && host.count > ".hf.co".count
            && !host.hasPrefix(".")
            && !host.contains("..")
    }

    package static func validateInitialURL(_ url: URL) throws(ModelStoreError) {
        guard isAllowedInitialURL(url) else {
            throw .untrustedHost(url.absoluteString)
        }
    }

    package static func validateRedirectURL(_ url: URL) throws(ModelStoreError) {
        guard isAllowedRedirectURL(url) else {
            throw .untrustedHost(url.absoluteString)
        }
    }

    private static func normalizedHTTPSHost(for url: URL) -> String? {
        guard url.scheme?.lowercased() == "https" else { return nil }
        guard url.user == nil, url.password == nil else { return nil }
        guard let rawHost = url.host?.lowercased(), !rawHost.isEmpty else { return nil }
        guard !rawHost.hasSuffix(".") else { return nil }
        return rawHost
    }
}

package struct ModelDownloadProgress: Sendable, Equatable {
    package let bytesReceived: Int64
    package let totalBytesExpected: Int64?

    package init(bytesReceived: Int64, totalBytesExpected: Int64?) {
        self.bytesReceived = bytesReceived
        self.totalBytesExpected = totalBytesExpected
    }
}

package protocol ModelDownloadTransport: Sendable {
    /// Downloads `url` into `partialURL`, resuming from the existing `.partial` file size via
    /// HTTP `Range: bytes=<offset>-` when present, reporting progress via `onProgress`, and
    /// handling HTTP 206 (append), 200 (restart from 0), and 416 (discard and restart from 0).
    func download(
        url: URL,
        to partialURL: URL,
        expectedBytes: Int64,
        onProgress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws
}

package final class URLSessionModelTransport: ModelDownloadTransport {
    private let session: URLSession

    package init(configuration: URLSessionConfiguration? = nil) {
        let resolved: URLSessionConfiguration
        if let configuration {
            resolved = configuration
        } else {
            resolved = URLSessionConfiguration.ephemeral
            resolved.httpCookieStorage = nil
            resolved.urlCredentialStorage = nil
            resolved.urlCache = nil
            resolved.waitsForConnectivity = false
            resolved.timeoutIntervalForRequest = 60
            resolved.timeoutIntervalForResource = 3600
        }
        self.session = URLSession(configuration: resolved)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    package func download(
        url: URL,
        to partialURL: URL,
        expectedBytes: Int64,
        onProgress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws {
        try ModelHostPolicy.validateInitialURL(url)
        try Task.checkCancellation()

        let parent = partialURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        var offset = try existingPartialSize(at: partialURL)
        for attempt in 0..<2 {
            try Task.checkCancellation()
            let outcome = try await performSingleAttempt(
                url: url,
                partialURL: partialURL,
                offset: offset,
                expectedBytes: expectedBytes,
                onProgress: onProgress
            )
            switch outcome {
            case .completed:
                return
            case .restartFromZero:
                try? FileManager.default.removeItem(at: partialURL)
                offset = 0
                if attempt == 1 {
                    throw ModelStoreError.downloadFailed(
                        modelID: "",
                        reason: "Server rejected range resume repeatedly for \(url.lastPathComponent)."
                    )
                }
            }
        }
    }

    private enum AttemptOutcome {
        case completed
        case restartFromZero
    }

    private func existingPartialSize(at url: URL) throws -> Int64 {
        var info = stat()
        let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return lstat(path, &info)
        }
        if result != 0 {
            if errno == ENOENT { return 0 }
            throw ModelStoreError.ioFailed("Could not inspect partial file at \(ModelStore.redactedPath(url)): errno \(errno).")
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw ModelStoreError.unsafePath("Partial download path is not a regular file: \(ModelStore.redactedPath(url)).")
        }
        return Int64(info.st_size)
    }

    private func performSingleAttempt(
        url: URL,
        partialURL: URL,
        offset: Int64,
        expectedBytes: Int64,
        onProgress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws -> AttemptOutcome {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if offset > 0 {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        }

        let delegate = TaskDelegate(
            partialURL: partialURL,
            requestedOffset: offset,
            expectedBytes: expectedBytes,
            onProgress: onProgress
        )

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<AttemptOutcome, Error>) in
                let task = session.dataTask(with: request)
                task.delegate = delegate
                if delegate.attach(task: task, continuation: continuation) {
                    task.resume()
                }
            }
        } onCancel: {
            delegate.cancel()
        }
    }

    private final class TaskDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private struct State: @unchecked Sendable {
            weak var task: URLSessionDataTask?
            var continuation: CheckedContinuation<AttemptOutcome, Error>?
            var fileDescriptor: Int32 = -1
            var bytesReceived: Int64 = 0
            var cancelledByCaller = false
            var shouldRestartFromZero = false
            var failure: Error?
            var finished = false
        }

        private let state = OSAllocatedUnfairLock(initialState: State())
        private let partialURL: URL
        private let requestedOffset: Int64
        private let expectedBytes: Int64
        private let onProgress: @Sendable (ModelDownloadProgress) -> Void

        init(
            partialURL: URL,
            requestedOffset: Int64,
            expectedBytes: Int64,
            onProgress: @escaping @Sendable (ModelDownloadProgress) -> Void
        ) {
            self.partialURL = partialURL
            self.requestedOffset = requestedOffset
            self.expectedBytes = expectedBytes
            self.onProgress = onProgress
        }

        func attach(
            task: URLSessionDataTask,
            continuation: CheckedContinuation<AttemptOutcome, Error>
        ) -> Bool {
            let shouldResume: Bool = state.withLock { state in
                if state.cancelledByCaller {
                    state.finished = true
                    return false
                }
                state.task = task
                state.continuation = continuation
                return true
            }
            if !shouldResume {
                continuation.resume(throwing: CancellationError())
            }
            return shouldResume
        }

        func cancel() {
            let currentTask: URLSessionDataTask? = state.withLock { state in
                state.cancelledByCaller = true
                return state.task
            }
            currentTask?.cancel()
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let targetURL = request.url else {
                recordFailureAndCancel(ModelStoreError.untrustedHost("<missing redirect URL>"), task: task)
                completionHandler(nil)
                return
            }
            do {
                try ModelHostPolicy.validateRedirectURL(targetURL)
            } catch {
                recordFailureAndCancel(error, task: task)
                completionHandler(nil)
                return
            }
            var forwarded = request
            if forwarded.value(forHTTPHeaderField: "Accept-Encoding") == nil {
                forwarded.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            }
            if requestedOffset > 0, forwarded.value(forHTTPHeaderField: "Range") == nil {
                forwarded.setValue("bytes=\(requestedOffset)-", forHTTPHeaderField: "Range")
            }
            completionHandler(forwarded)
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse else {
                recordFailure(ModelStoreError.downloadFailed(modelID: "", reason: "Non-HTTP response received."))
                completionHandler(.cancel)
                return
            }

            if http.statusCode == 416 {
                state.withLock { $0.shouldRestartFromZero = true }
                completionHandler(.cancel)
                return
            }

            if http.statusCode == 206 {
                guard !Self.hasNonIdentityContentEncoding(http),
                      let rangeHeader = http.value(forHTTPHeaderField: "Content-Range"),
                      let parsedRange = Self.parseContentRange(rangeHeader),
                      parsedRange.start == requestedOffset else {
                    state.withLock { $0.shouldRestartFromZero = true }
                    completionHandler(.cancel)
                    return
                }
                if let total = parsedRange.total, total != expectedBytes {
                    recordFailure(ModelStoreError.sizeMismatch(
                        modelID: "",
                        file: partialURL.lastPathComponent,
                        expected: expectedBytes,
                        actual: total
                    ))
                    completionHandler(.cancel)
                    return
                }
                if parsedRange.end + 1 > expectedBytes {
                    recordFailure(ModelStoreError.sizeMismatch(
                        modelID: "",
                        file: partialURL.lastPathComponent,
                        expected: expectedBytes,
                        actual: parsedRange.end + 1
                    ))
                    completionHandler(.cancel)
                    return
                }
                if let contentLength = Self.knownContentLength(for: http),
                   requestedOffset + contentLength > expectedBytes {
                    recordFailure(ModelStoreError.sizeMismatch(
                        modelID: "",
                        file: partialURL.lastPathComponent,
                        expected: expectedBytes,
                        actual: requestedOffset + contentLength
                    ))
                    completionHandler(.cancel)
                    return
                }
                do {
                    let fd = try openForResume(offset: requestedOffset)
                    state.withLock { state in
                        state.fileDescriptor = fd
                        state.bytesReceived = requestedOffset
                    }
                    onProgress(ModelDownloadProgress(bytesReceived: requestedOffset, totalBytesExpected: expectedBytes))
                    completionHandler(.allow)
                } catch {
                    recordFailure(error)
                    completionHandler(.cancel)
                }
                return
            }

            if http.statusCode == 200 {
                if let contentLength = Self.knownContentLength(for: http),
                   contentLength != expectedBytes {
                    recordFailure(ModelStoreError.sizeMismatch(
                        modelID: "",
                        file: partialURL.lastPathComponent,
                        expected: expectedBytes,
                        actual: contentLength
                    ))
                    completionHandler(.cancel)
                    return
                }
                do {
                    let fd = try openForFreshWrite()
                    state.withLock { state in
                        state.fileDescriptor = fd
                        state.bytesReceived = 0
                    }
                    onProgress(ModelDownloadProgress(bytesReceived: 0, totalBytesExpected: expectedBytes))
                    completionHandler(.allow)
                } catch {
                    recordFailure(error)
                    completionHandler(.cancel)
                }
                return
            }

            recordFailure(ModelStoreError.downloadFailed(
                modelID: "",
                reason: "Unexpected HTTP status \(http.statusCode) for \(partialURL.lastPathComponent)."
            ))
            completionHandler(.cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !data.isEmpty else { return }
            let snapshot: (fd: Int32, alreadyFailed: Bool, projectedTotal: Int64) = state.withLock { state in
                (
                    state.fileDescriptor,
                    state.failure != nil || state.shouldRestartFromZero || state.cancelledByCaller,
                    state.bytesReceived + Int64(data.count)
                )
            }
            guard snapshot.fd >= 0, !snapshot.alreadyFailed else { return }

            if snapshot.projectedTotal > expectedBytes {
                recordFailureAndCancel(
                    ModelStoreError.sizeMismatch(
                        modelID: "",
                        file: partialURL.lastPathComponent,
                        expected: expectedBytes,
                        actual: snapshot.projectedTotal
                    ),
                    task: dataTask
                )
                return
            }

            do {
                try writeAll(data, to: snapshot.fd)
            } catch {
                recordFailureAndCancel(error, task: dataTask)
                return
            }

            let totalSoFar: Int64 = state.withLock { state in
                state.bytesReceived += Int64(data.count)
                return state.bytesReceived
            }

            onProgress(ModelDownloadProgress(bytesReceived: totalSoFar, totalBytesExpected: expectedBytes))
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let completion: (
                fdToClose: Int32,
                continuation: CheckedContinuation<AttemptOutcome, Error>?,
                restart: Bool,
                recordedFailure: Error?,
                wasCancelled: Bool
            ) = state.withLock { state in
                let fd = state.fileDescriptor
                state.fileDescriptor = -1
                guard !state.finished, let continuation = state.continuation else {
                    return (fd, nil, false, nil, false)
                }
                state.finished = true
                state.continuation = nil
                return (fd, continuation, state.shouldRestartFromZero, state.failure, state.cancelledByCaller)
            }
            if completion.fdToClose >= 0 {
                close(completion.fdToClose)
            }
            guard let continuation = completion.continuation else { return }

            if completion.restart {
                continuation.resume(returning: .restartFromZero)
                return
            }
            if let recordedFailure = completion.recordedFailure {
                continuation.resume(throwing: recordedFailure)
                return
            }
            if let error {
                let nsError = error as NSError
                if completion.wasCancelled || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if nsError.domain == NSURLErrorDomain {
                    switch nsError.code {
                    case NSURLErrorNetworkConnectionLost,
                         NSURLErrorCannotFindHost,
                         NSURLErrorCannotConnectToHost,
                         NSURLErrorTimedOut,
                         NSURLErrorNotConnectedToInternet,
                         NSURLErrorDataNotAllowed,
                         NSURLErrorInternationalRoamingOff:
                        continuation.resume(throwing: ModelStoreError.offline(error.localizedDescription))
                        return
                    default:
                        break
                    }
                }
                continuation.resume(throwing: ModelStoreError.downloadFailed(
                    modelID: "",
                    reason: error.localizedDescription
                ))
                return
            }
            continuation.resume(returning: .completed)
        }

        private func recordFailure(_ error: Error) {
            state.withLock { state in
                if state.failure == nil { state.failure = error }
            }
        }

        private func recordFailureAndCancel(_ error: Error, task: URLSessionTask) {
            recordFailure(error)
            task.cancel()
        }

        private func openForFreshWrite() throws -> Int32 {
            let fd = partialURL.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { errno = EINVAL; return -1 }
                return open(path, O_CREAT | O_WRONLY | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
            }
            guard fd >= 0 else {
                let code = errno
                if code == ELOOP {
                    throw ModelStoreError.unsafePath("Partial file is a symlink: \(ModelStore.redactedPath(partialURL)).")
                }
                if code == ENOSPC || code == EDQUOT {
                    let available = (try? ModelStore.defaultAvailableDiskSpace(at: partialURL.deletingLastPathComponent())) ?? 0
                    throw ModelStoreError.insufficientDiskSpace(required: expectedBytes, available: available)
                }
                throw ModelStoreError.ioFailed("Could not open partial file for write at \(ModelStore.redactedPath(partialURL)): errno \(code).")
            }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                close(fd)
                throw ModelStoreError.unsafePath("Partial file is not a regular file: \(ModelStore.redactedPath(partialURL)).")
            }
            return fd
        }

        private func openForResume(offset: Int64) throws -> Int32 {
            let fd = partialURL.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { errno = EINVAL; return -1 }
                return open(path, O_CREAT | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            }
            guard fd >= 0 else {
                let code = errno
                if code == ELOOP {
                    throw ModelStoreError.unsafePath("Partial file is a symlink: \(ModelStore.redactedPath(partialURL)).")
                }
                if code == ENOSPC || code == EDQUOT {
                    let available = (try? ModelStore.defaultAvailableDiskSpace(at: partialURL.deletingLastPathComponent())) ?? 0
                    throw ModelStoreError.insufficientDiskSpace(required: expectedBytes, available: available)
                }
                throw ModelStoreError.ioFailed("Could not open partial file for resume at \(ModelStore.redactedPath(partialURL)): errno \(code).")
            }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                close(fd)
                throw ModelStoreError.unsafePath("Partial file is not a regular file: \(ModelStore.redactedPath(partialURL)).")
            }
            guard ftruncate(fd, off_t(offset)) == 0, lseek(fd, off_t(offset), SEEK_SET) == off_t(offset) else {
                let code = errno
                close(fd)
                throw ModelStoreError.ioFailed("Could not seek partial file to \(offset): errno \(code).")
            }
            return fd
        }

        private func writeAll(_ data: Data, to fd: Int32) throws {
            try data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var written = 0
                while written < raw.count {
                    let count = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                    if count < 0 {
                        let code = errno
                        if code == EINTR { continue }
                        if code == ENOSPC || code == EDQUOT {
                            let available = (try? ModelStore.defaultAvailableDiskSpace(
                                at: partialURL.deletingLastPathComponent()
                            )) ?? 0
                            throw ModelStoreError.insufficientDiskSpace(required: expectedBytes, available: available)
                        }
                        throw ModelStoreError.ioFailed("Failed writing download data: errno \(code).")
                    }
                    written += count
                }
            }
        }

        private static func hasNonIdentityContentEncoding(_ response: HTTPURLResponse) -> Bool {
            guard let raw = response.value(forHTTPHeaderField: "Content-Encoding")?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else {
                return false
            }
            return raw.lowercased() != "identity"
        }

        private static func knownContentLength(for response: HTTPURLResponse) -> Int64? {
            if hasNonIdentityContentEncoding(response) {
                return nil
            }
            if response.expectedContentLength >= 0 {
                return response.expectedContentLength
            }
            if let raw = response.value(forHTTPHeaderField: "Content-Length")?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = Int64(raw), parsed >= 0 {
                return parsed
            }
            return nil
        }

        private static func parseContentRange(_ header: String) -> (start: Int64, end: Int64, total: Int64?)? {
            let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count > 6, trimmed.prefix(6).lowercased() == "bytes " else { return nil }
            let spec = trimmed.dropFirst(6).trimmingCharacters(in: .whitespaces)
            let slashParts = spec.split(separator: "/", omittingEmptySubsequences: false)
            guard slashParts.count == 2 else { return nil }
            let rangePart = slashParts[0]
            let totalPart = slashParts[1]
            let dashParts = rangePart.split(separator: "-", omittingEmptySubsequences: false)
            guard dashParts.count == 2,
                  let start = Int64(dashParts[0]),
                  let end = Int64(dashParts[1]),
                  start >= 0, end >= start else {
                return nil
            }
            if totalPart == "*" {
                return (start, end, nil)
            }
            guard let total = Int64(totalPart), total > end else { return nil }
            return (start, end, total)
        }
    }
}
