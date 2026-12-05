import Darwin
import Foundation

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

    package init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 3600
        self.session = URLSession(configuration: configuration)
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
            throw ModelStoreError.ioFailed("Could not inspect partial file at \(url.path): errno \(errno).")
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw ModelStoreError.unsafePath("Partial download path is not a regular file: \(url.path).")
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
        private let lock = NSLock()
        private let partialURL: URL
        private let requestedOffset: Int64
        private let expectedBytes: Int64
        private let maxAllowedBytes: Int64
        private let onProgress: @Sendable (ModelDownloadProgress) -> Void

        private weak var task: URLSessionDataTask?
        private var continuation: CheckedContinuation<AttemptOutcome, Error>?
        private var fileDescriptor: Int32 = -1
        private var bytesReceived: Int64 = 0
        private var cancelledByCaller = false
        private var shouldRestartFromZero = false
        private var failure: Error?
        private var finished = false

        init(
            partialURL: URL,
            requestedOffset: Int64,
            expectedBytes: Int64,
            onProgress: @escaping @Sendable (ModelDownloadProgress) -> Void
        ) {
            self.partialURL = partialURL
            self.requestedOffset = requestedOffset
            self.expectedBytes = expectedBytes
            self.maxAllowedBytes = max(expectedBytes + 16 * 1024 * 1024, expectedBytes * 2)
            self.onProgress = onProgress
        }

        func attach(
            task: URLSessionDataTask,
            continuation: CheckedContinuation<AttemptOutcome, Error>
        ) -> Bool {
            lock.lock()
            if cancelledByCaller {
                finished = true
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return false
            }
            self.task = task
            self.continuation = continuation
            lock.unlock()
            return true
        }

        func cancel() {
            lock.lock()
            cancelledByCaller = true
            let currentTask = task
            lock.unlock()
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
                lock.lock()
                shouldRestartFromZero = true
                lock.unlock()
                completionHandler(.cancel)
                return
            }

            if http.statusCode == 206 {
                if let rangeHeader = http.value(forHTTPHeaderField: "Content-Range"),
                   !Self.contentRangeStarts(rangeHeader, at: requestedOffset) {
                    lock.lock()
                    shouldRestartFromZero = true
                    lock.unlock()
                    completionHandler(.cancel)
                    return
                }
                do {
                    let fd = try openForResume(offset: requestedOffset)
                    lock.lock()
                    fileDescriptor = fd
                    bytesReceived = requestedOffset
                    lock.unlock()
                    onProgress(ModelDownloadProgress(bytesReceived: requestedOffset, totalBytesExpected: expectedBytes))
                    completionHandler(.allow)
                } catch {
                    recordFailure(error)
                    completionHandler(.cancel)
                }
                return
            }

            if http.statusCode == 200 {
                do {
                    let fd = try openForFreshWrite()
                    lock.lock()
                    fileDescriptor = fd
                    bytesReceived = 0
                    lock.unlock()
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
            lock.lock()
            let fd = fileDescriptor
            let alreadyFailed = failure != nil || shouldRestartFromZero || cancelledByCaller
            lock.unlock()
            guard fd >= 0, !alreadyFailed else { return }

            do {
                try writeAll(data, to: fd)
            } catch {
                recordFailureAndCancel(error, task: dataTask)
                return
            }

            lock.lock()
            bytesReceived += Int64(data.count)
            let totalSoFar = bytesReceived
            lock.unlock()

            if totalSoFar > maxAllowedBytes {
                recordFailureAndCancel(
                    ModelStoreError.sizeMismatch(
                        modelID: "",
                        file: partialURL.lastPathComponent,
                        expected: expectedBytes,
                        actual: totalSoFar
                    ),
                    task: dataTask
                )
                return
            }

            onProgress(ModelDownloadProgress(bytesReceived: totalSoFar, totalBytesExpected: expectedBytes))
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            if fileDescriptor >= 0 {
                close(fileDescriptor)
                fileDescriptor = -1
            }
            guard !finished, let continuation = self.continuation else {
                lock.unlock()
                return
            }
            finished = true
            self.continuation = nil
            let restart = shouldRestartFromZero
            let recordedFailure = failure
            let wasCancelled = cancelledByCaller
            lock.unlock()

            if restart {
                continuation.resume(returning: .restartFromZero)
                return
            }
            if let recordedFailure {
                continuation.resume(throwing: recordedFailure)
                return
            }
            if let error {
                let nsError = error as NSError
                if wasCancelled || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if nsError.domain == NSURLErrorDomain,
                   nsError.code == NSURLErrorNotConnectedToInternet || nsError.code == NSURLErrorDataNotAllowed {
                    continuation.resume(throwing: ModelStoreError.offline(error.localizedDescription))
                    return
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
            lock.lock()
            if failure == nil { failure = error }
            lock.unlock()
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
                throw ModelStoreError.ioFailed("Could not open partial file for write at \(partialURL.path): errno \(errno).")
            }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                close(fd)
                throw ModelStoreError.unsafePath("Partial file is not a regular file: \(partialURL.path).")
            }
            return fd
        }

        private func openForResume(offset: Int64) throws -> Int32 {
            let fd = partialURL.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { errno = EINVAL; return -1 }
                return open(path, O_CREAT | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            }
            guard fd >= 0 else {
                throw ModelStoreError.ioFailed("Could not open partial file for resume at \(partialURL.path): errno \(errno).")
            }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                close(fd)
                throw ModelStoreError.unsafePath("Partial file is not a regular file: \(partialURL.path).")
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
                        if errno == EINTR { continue }
                        throw ModelStoreError.ioFailed("Failed writing download data: errno \(errno).")
                    }
                    written += count
                }
            }
        }

        private static func contentRangeStarts(_ header: String, at offset: Int64) -> Bool {
            let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.lowercased().hasPrefix("bytes ") else { return false }
            let spec = trimmed.dropFirst(6)
            guard let dashIndex = spec.firstIndex(of: "-") else { return false }
            guard let start = Int64(spec[..<dashIndex]) else { return false }
            return start == offset
        }
    }
}
