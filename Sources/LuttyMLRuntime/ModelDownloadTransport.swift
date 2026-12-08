import CryptoKit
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

package struct PersistedDownloadResume: Codable, Equatable, Sendable {
    package let key: String
    package let url: URL
    package let partialPath: String
    package let expectedBytes: Int64
    package let bytesReceived: Int64
    package let resumeDataFileName: String?
    package let savedAt: Date
    package let modelID: String?
    package let displayTitle: String?

    package init(
        key: String,
        url: URL,
        partialPath: String,
        expectedBytes: Int64,
        bytesReceived: Int64,
        resumeDataFileName: String? = nil,
        savedAt: Date = .now,
        modelID: String? = nil,
        displayTitle: String? = nil
    ) {
        self.key = key
        self.url = url
        self.partialPath = partialPath
        self.expectedBytes = expectedBytes
        self.bytesReceived = bytesReceived
        self.resumeDataFileName = resumeDataFileName
        self.savedAt = savedAt
        self.modelID = modelID
        self.displayTitle = displayTitle
    }

    package var partialURL: URL {
        URL(fileURLWithPath: partialPath).standardizedFileURL
    }

    package var fraction: Double? {
        guard expectedBytes > 0 else { return nil }
        return min(1.0, max(0.0, Double(bytesReceived) / Double(expectedBytes)))
    }

    package var hasSavedProgress: Bool {
        bytesReceived > 0 || resumeDataFileName != nil
    }
}

/// Persists `URLSessionDownloadTask` resume data and partial-file progress metadata to disk
/// so paused or interrupted downloads survive quit/relaunch (`UX-208`, `UX-285`).
package final class ModelDownloadResumeStore: Sendable {
    package let baseDirectory: URL
    private let lock = OSAllocatedUnfairLock<Int>(initialState: 0)

    package static func defaultBaseDirectory() -> URL {
        ModelStore.defaultRootDirectory()
            .appending(path: ".resume", directoryHint: .isDirectory)
            .standardizedFileURL
    }

    package static func key(for url: URL, partialURL: URL) -> String {
        "\(url.absoluteString)\n\(partialURL.standardizedFileURL.path)"
    }

    package init(baseDirectory: URL? = nil) {
        self.baseDirectory = (baseDirectory ?? Self.defaultBaseDirectory()).standardizedFileURL
    }

    @discardableResult
    package func save(_ record: PersistedDownloadResume, resumeData: Data? = nil) throws -> PersistedDownloadResume {
        try lock.withLock { _ in
            try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
            let stem = Self.fileStem(forKey: record.key)
            let metaURL = baseDirectory.appending(path: "\(stem).json")
            let dataFileName = "\(stem).resumedata"
            let dataURL = baseDirectory.appending(path: dataFileName)

            let persistedFileName: String?
            if let resumeData, !resumeData.isEmpty {
                try resumeData.write(to: dataURL, options: [.atomic])
                persistedFileName = dataFileName
            } else {
                try? FileManager.default.removeItem(at: dataURL)
                persistedFileName = nil
            }

            let stored = PersistedDownloadResume(
                key: record.key,
                url: record.url,
                partialPath: record.partialPath,
                expectedBytes: record.expectedBytes,
                bytesReceived: record.bytesReceived,
                resumeDataFileName: persistedFileName,
                savedAt: record.savedAt,
                modelID: record.modelID,
                displayTitle: record.displayTitle
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let encoded = try encoder.encode(stored)
            try encoded.write(to: metaURL, options: [.atomic])
            return stored
        }
    }

    package func load(forKey key: String) -> (record: PersistedDownloadResume, resumeData: Data?)? {
        lock.withLock { _ in
            let stem = Self.fileStem(forKey: key)
            let metaURL = baseDirectory.appending(path: "\(stem).json")
            guard let raw = try? Data(contentsOf: metaURL) else { return nil }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let record = try? decoder.decode(PersistedDownloadResume.self, from: raw) else {
                return nil
            }
            let resumeData: Data?
            if let fileName = record.resumeDataFileName {
                let dataURL = baseDirectory.appending(path: fileName)
                resumeData = try? Data(contentsOf: dataURL)
            } else {
                resumeData = nil
            }
            return (record, resumeData)
        }
    }

    package func loadAll() -> [PersistedDownloadResume] {
        lock.withLock { _ in
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: baseDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                return []
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return files
                .filter { $0.pathExtension == "json" }
                .compactMap { fileURL -> PersistedDownloadResume? in
                    guard let raw = try? Data(contentsOf: fileURL) else { return nil }
                    return try? decoder.decode(PersistedDownloadResume.self, from: raw)
                }
                .sorted { $0.savedAt > $1.savedAt }
        }
    }

    package func remove(forKey key: String) {
        lock.withLock { _ in
            let stem = Self.fileStem(forKey: key)
            let metaURL = baseDirectory.appending(path: "\(stem).json")
            let dataURL = baseDirectory.appending(path: "\(stem).resumedata")
            if FileManager.default.fileExists(atPath: metaURL.path) {
                try? FileManager.default.removeItem(at: metaURL)
            }
            if FileManager.default.fileExists(atPath: dataURL.path) {
                try? FileManager.default.removeItem(at: dataURL)
            }
        }
    }

    package func clearAll() {
        lock.withLock { _ in
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: baseDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                return
            }
            for file in files where file.pathExtension == "json" || file.pathExtension == "resumedata" {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private static func fileStem(forKey key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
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

    /// Pauses an active download identified by `key`, persisting resume metadata and `resumeData` to disk.
    func pauseDownload(forKey key: String) async -> PersistedDownloadResume?

    /// Pauses an active download targeting `partialURL`, persisting resume metadata and `resumeData` to disk.
    func pauseDownload(partialURL: URL) async -> PersistedDownloadResume?

    /// Pauses an active download belonging to `modelID`, persisting resume metadata and `resumeData` to disk.
    func pauseDownload(modelID: String) async -> PersistedDownloadResume?

    /// Pauses all active downloads (for app quit), persisting resume metadata and `resumeData` to disk.
    func pauseAllDownloads() async -> [PersistedDownloadResume]

    /// Lists persisted resume records stored on disk so relaunch can surface Resume Download.
    func savedResumes() -> [PersistedDownloadResume]

    /// Removes a persisted resume record from disk.
    func clearSavedResume(forKey key: String)
}

package extension ModelDownloadTransport {
    func pauseDownload(forKey key: String) async -> PersistedDownloadResume? { nil }
    func pauseDownload(partialURL: URL) async -> PersistedDownloadResume? { nil }
    func pauseDownload(modelID: String) async -> PersistedDownloadResume? { nil }
    func pauseAllDownloads() async -> [PersistedDownloadResume] { [] }
    func savedResumes() -> [PersistedDownloadResume] { [] }
    func clearSavedResume(forKey key: String) {}
}

package final class URLSessionModelTransport: ModelDownloadTransport {
    private enum ActiveTransfer: Sendable {
        case data(
            key: String,
            url: URL,
            partialURL: URL,
            expectedBytes: Int64,
            modelID: String?,
            displayTitle: String?,
            delegate: TaskDelegate
        )
        case download(
            key: String,
            url: URL,
            partialURL: URL,
            expectedBytes: Int64,
            modelID: String?,
            displayTitle: String?,
            delegate: DownloadTaskDelegate
        )

        var key: String {
            switch self {
            case .data(let key, _, _, _, _, _, _),
                 .download(let key, _, _, _, _, _, _):
                return key
            }
        }

        var partialPath: String {
            switch self {
            case .data(_, _, let partialURL, _, _, _, _),
                 .download(_, _, let partialURL, _, _, _, _):
                return partialURL.standardizedFileURL.path
            }
        }

        var modelID: String? {
            switch self {
            case .data(_, _, _, _, let modelID, _, _),
                 .download(_, _, _, _, let modelID, _, _):
                return modelID
            }
        }
    }

    private let session: URLSession
    package let resumeStore: ModelDownloadResumeStore
    private let activeTransfers = OSAllocatedUnfairLock<[String: ActiveTransfer]>(initialState: [:])

    package init(
        configuration: URLSessionConfiguration? = nil,
        resumeStore: ModelDownloadResumeStore = ModelDownloadResumeStore()
    ) {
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
        self.resumeStore = resumeStore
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
        try await downloadWithMetadata(
            key: nil,
            modelID: nil,
            displayTitle: nil,
            url: url,
            to: partialURL,
            expectedBytes: expectedBytes,
            onProgress: onProgress
        )
    }

    /// Downloads `url` into `partialURL` with `URLSessionDownloadTask` `resumeData` capture on pause
    /// and persistent resume metadata across app relaunches (`UX-208`, `UX-285`).
    package func downloadResumable(
        key: String? = nil,
        modelID: String? = nil,
        displayTitle: String? = nil,
        url: URL,
        to partialURL: URL,
        expectedBytes: Int64,
        onProgress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws {
        try ModelHostPolicy.validateInitialURL(url)
        try Task.checkCancellation()

        let parent = partialURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let resolvedKey = key ?? ModelDownloadResumeStore.key(for: url, partialURL: partialURL)
        let saved = resumeStore.load(forKey: resolvedKey)
        let effectiveModelID = modelID ?? saved?.record.modelID
        let effectiveTitle = displayTitle ?? saved?.record.displayTitle

        // If we have saved URLSessionDownloadTask resumeData, try resuming with it first.
        // If the OS purged the temp file across a reboot or the resumeData is invalid, clear it
        // and fall back cleanly to partial-file HTTP Range resume or a fresh download.
        if let resumeData = saved?.resumeData, !resumeData.isEmpty {
            if !Self.isStructurallyValidResumeData(resumeData) {
                resumeStore.remove(forKey: resolvedKey)
            } else {
                do {
                    let outcome = try await performDownloadTaskAttempt(
                        key: resolvedKey,
                        url: url,
                        partialURL: partialURL,
                        expectedBytes: expectedBytes,
                        modelID: effectiveModelID,
                        displayTitle: effectiveTitle,
                        resumeData: resumeData,
                        onProgress: onProgress
                    )
                    switch outcome {
                    case .completed:
                        resumeStore.remove(forKey: resolvedKey)
                        return
                    case .restartFromZero:
                        resumeStore.remove(forKey: resolvedKey)
                        try? FileManager.default.removeItem(at: partialURL)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch let storeError as ModelStoreError {
                    switch storeError {
                    case .offline, .untrustedHost, .insufficientDiskSpace, .unsafePath:
                        throw storeError
                    default:
                        try Task.checkCancellation()
                        resumeStore.remove(forKey: resolvedKey)
                    }
                } catch {
                    try Task.checkCancellation()
                    resumeStore.remove(forKey: resolvedKey)
                }
            }
        }

        // If a partial file already exists on disk (e.g. from Range streaming or a paused data task),
        // resume via HTTP Range from the saved byte offset.
        if try existingPartialSize(at: partialURL) > 0 {
            try await downloadWithMetadata(
                key: resolvedKey,
                modelID: effectiveModelID,
                displayTitle: effectiveTitle,
                url: url,
                to: partialURL,
                expectedBytes: expectedBytes,
                onProgress: onProgress
            )
            return
        }

        // Fresh resumable download via URLSessionDownloadTask so pausing captures URLSession resumeData.
        for attempt in 0..<2 {
            try Task.checkCancellation()
            let outcome = try await performDownloadTaskAttempt(
                key: resolvedKey,
                url: url,
                partialURL: partialURL,
                expectedBytes: expectedBytes,
                modelID: effectiveModelID,
                displayTitle: effectiveTitle,
                resumeData: nil,
                onProgress: onProgress
            )
            switch outcome {
            case .completed:
                resumeStore.remove(forKey: resolvedKey)
                return
            case .restartFromZero:
                resumeStore.remove(forKey: resolvedKey)
                try? FileManager.default.removeItem(at: partialURL)
                if attempt == 1 {
                    throw ModelStoreError.downloadFailed(
                        modelID: effectiveModelID ?? "",
                        reason: "Server rejected download repeatedly for \(url.lastPathComponent)."
                    )
                }
            }
        }
    }

    package func pauseDownload(forKey key: String) async -> PersistedDownloadResume? {
        let transfer = activeTransfers.withLock { $0[key] }
        guard let transfer else { return nil }
        return await pauseTransfer(transfer)
    }

    package func pauseDownload(partialURL: URL) async -> PersistedDownloadResume? {
        let targetPath = partialURL.standardizedFileURL.path
        let transfer = activeTransfers.withLock { transfers in
            transfers.values.first { $0.partialPath == targetPath }
        }
        guard let transfer else { return nil }
        return await pauseTransfer(transfer)
    }

    package func pauseDownload(modelID: String) async -> PersistedDownloadResume? {
        let transfer = activeTransfers.withLock { transfers in
            transfers.values.first { $0.modelID == modelID }
        }
        guard let transfer else { return nil }
        return await pauseTransfer(transfer)
    }

    package func pauseAllDownloads() async -> [PersistedDownloadResume] {
        let transfers = activeTransfers.withLock { Array($0.values) }
        var persisted: [PersistedDownloadResume] = []
        for transfer in transfers {
            if let record = await pauseTransfer(transfer) {
                persisted.append(record)
            }
        }
        return persisted
    }

    package func savedResumes() -> [PersistedDownloadResume] {
        resumeStore.loadAll()
    }

    package func clearSavedResume(forKey key: String) {
        resumeStore.remove(forKey: key)
    }

    private static func isStructurallyValidResumeData(_ data: Data) -> Bool {
        guard !data.isEmpty,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              !plist.isEmpty
        else { return false }
        if let localPath = plist["NSURLSessionResumeInfoLocalPath"] as? String,
           !FileManager.default.fileExists(atPath: localPath) {
            return false
        }
        return true
    }

    private func pauseTransfer(_ transfer: ActiveTransfer) async -> PersistedDownloadResume? {
        switch transfer {
        case .data(let key, let url, let partialURL, let expectedBytes, let modelID, let displayTitle, let delegate):
            let bytes = delegate.pause()
            let onDisk = (try? existingPartialSize(at: partialURL)) ?? 0
            let received = max(bytes, onDisk)
            let record = PersistedDownloadResume(
                key: key,
                url: url,
                partialPath: partialURL.standardizedFileURL.path,
                expectedBytes: expectedBytes,
                bytesReceived: received,
                resumeDataFileName: nil,
                savedAt: .now,
                modelID: modelID,
                displayTitle: displayTitle
            )
            return try? resumeStore.save(record, resumeData: nil)

        case .download(let key, let url, let partialURL, let expectedBytes, let modelID, let displayTitle, let delegate):
            let paused = await delegate.pause()
            let record = PersistedDownloadResume(
                key: key,
                url: url,
                partialPath: partialURL.standardizedFileURL.path,
                expectedBytes: expectedBytes,
                bytesReceived: paused.bytesReceived,
                resumeDataFileName: nil,
                savedAt: .now,
                modelID: modelID,
                displayTitle: displayTitle
            )
            return try? resumeStore.save(record, resumeData: paused.resumeData)
        }
    }

    private func downloadWithMetadata(
        key: String?,
        modelID: String?,
        displayTitle: String?,
        url: URL,
        to partialURL: URL,
        expectedBytes: Int64,
        onProgress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws {
        try ModelHostPolicy.validateInitialURL(url)
        try Task.checkCancellation()

        let parent = partialURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let resolvedKey = key ?? ModelDownloadResumeStore.key(for: url, partialURL: partialURL)
        var offset = try existingPartialSize(at: partialURL)
        for attempt in 0..<2 {
            try Task.checkCancellation()
            let outcome = try await performSingleAttempt(
                key: resolvedKey,
                modelID: modelID,
                displayTitle: displayTitle,
                url: url,
                partialURL: partialURL,
                offset: offset,
                expectedBytes: expectedBytes,
                onProgress: onProgress
            )
            switch outcome {
            case .completed:
                resumeStore.remove(forKey: resolvedKey)
                return
            case .restartFromZero:
                try? FileManager.default.removeItem(at: partialURL)
                offset = 0
                if attempt == 1 {
                    throw ModelStoreError.downloadFailed(
                        modelID: modelID ?? "",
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
        key: String,
        modelID: String?,
        displayTitle: String?,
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

        activeTransfers.withLock {
            $0[key] = .data(
                key: key,
                url: url,
                partialURL: partialURL,
                expectedBytes: expectedBytes,
                modelID: modelID,
                displayTitle: displayTitle,
                delegate: delegate
            )
        }
        defer {
            activeTransfers.withLock {
                if case .data(_, _, _, _, _, _, let activeDelegate) = $0[key], activeDelegate === delegate {
                    $0.removeValue(forKey: key)
                }
            }
        }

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

    private func performDownloadTaskAttempt(
        key: String,
        url: URL,
        partialURL: URL,
        expectedBytes: Int64,
        modelID: String?,
        displayTitle: String?,
        resumeData: Data?,
        onProgress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws -> AttemptOutcome {
        let store = self.resumeStore
        let delegate = DownloadTaskDelegate(
            partialURL: partialURL,
            expectedBytes: expectedBytes,
            onProgress: onProgress,
            onUnexpectedResumeData: { data, bytesReceived in
                let record = PersistedDownloadResume(
                    key: key,
                    url: url,
                    partialPath: partialURL.standardizedFileURL.path,
                    expectedBytes: expectedBytes,
                    bytesReceived: bytesReceived,
                    resumeDataFileName: nil,
                    savedAt: .now,
                    modelID: modelID,
                    displayTitle: displayTitle
                )
                _ = try? store.save(record, resumeData: data)
            }
        )

        activeTransfers.withLock {
            $0[key] = .download(
                key: key,
                url: url,
                partialURL: partialURL,
                expectedBytes: expectedBytes,
                modelID: modelID,
                displayTitle: displayTitle,
                delegate: delegate
            )
        }
        defer {
            activeTransfers.withLock {
                if case .download(_, _, _, _, _, _, let activeDelegate) = $0[key], activeDelegate === delegate {
                    $0.removeValue(forKey: key)
                }
            }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<AttemptOutcome, Error>) in
                let task: URLSessionDownloadTask
                if let resumeData {
                    task = session.downloadTask(withResumeData: resumeData)
                } else {
                    var request = URLRequest(url: url)
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                    task = session.downloadTask(with: request)
                }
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

        func pause() -> Int64 {
            let snapshot: (task: URLSessionDataTask?, bytesReceived: Int64) = state.withLock { state in
                state.cancelledByCaller = true
                return (state.task, state.bytesReceived)
            }
            snapshot.task?.cancel()
            return snapshot.bytesReceived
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
            forwarded.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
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

    private final class DownloadTaskDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private struct State: @unchecked Sendable {
            weak var task: URLSessionDownloadTask?
            var continuation: CheckedContinuation<AttemptOutcome, Error>?
            var bytesReceived: Int64 = 0
            var cancelledByCaller = false
            var pausedByCaller = false
            var shouldRestartFromZero = false
            var downloadedFileMoved = false
            var failure: Error?
            var finished = false
        }

        private let state = OSAllocatedUnfairLock(initialState: State())
        private let partialURL: URL
        private let expectedBytes: Int64
        private let onProgress: @Sendable (ModelDownloadProgress) -> Void
        private let onUnexpectedResumeData: @Sendable (Data, Int64) -> Void

        init(
            partialURL: URL,
            expectedBytes: Int64,
            onProgress: @escaping @Sendable (ModelDownloadProgress) -> Void,
            onUnexpectedResumeData: @escaping @Sendable (Data, Int64) -> Void
        ) {
            self.partialURL = partialURL
            self.expectedBytes = expectedBytes
            self.onProgress = onProgress
            self.onUnexpectedResumeData = onUnexpectedResumeData
        }

        func attach(
            task: URLSessionDownloadTask,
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
            let currentTask: URLSessionDownloadTask? = state.withLock { state in
                state.cancelledByCaller = true
                return state.task
            }
            currentTask?.cancel()
        }

        func pause() async -> (resumeData: Data?, bytesReceived: Int64) {
            let snapshot: (task: URLSessionDownloadTask?, bytesReceived: Int64) = state.withLock { state in
                state.pausedByCaller = true
                state.cancelledByCaller = true
                return (state.task, state.bytesReceived)
            }
            guard let task = snapshot.task else {
                return (nil, snapshot.bytesReceived)
            }
            let resumeData: Data? = await withCheckedContinuation { continuation in
                task.cancel { data in
                    continuation.resume(returning: data)
                }
            }
            let latestBytes = state.withLock { $0.bytesReceived }
            return (resumeData, max(snapshot.bytesReceived, latestBytes))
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
            forwarded.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            completionHandler(forwarded)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didResumeAtOffset fileOffset: Int64,
            expectedTotalBytes: Int64
        ) {
            let received = max(0, fileOffset)
            state.withLock { $0.bytesReceived = max($0.bytesReceived, received) }
            onProgress(ModelDownloadProgress(bytesReceived: received, totalBytesExpected: expectedBytes))
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            if totalBytesWritten > expectedBytes {
                recordFailureAndCancel(
                    ModelStoreError.sizeMismatch(
                        modelID: "",
                        file: partialURL.lastPathComponent,
                        expected: expectedBytes,
                        actual: totalBytesWritten
                    ),
                    task: downloadTask
                )
                return
            }
            state.withLock { $0.bytesReceived = max($0.bytesReceived, totalBytesWritten) }
            onProgress(ModelDownloadProgress(bytesReceived: totalBytesWritten, totalBytesExpected: expectedBytes))
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            if let http = downloadTask.response as? HTTPURLResponse {
                if http.statusCode == 416 {
                    state.withLock { $0.shouldRestartFromZero = true }
                    return
                }
                guard http.statusCode == 200 || http.statusCode == 206 else {
                    recordFailure(ModelStoreError.downloadFailed(
                        modelID: "",
                        reason: "Unexpected HTTP status \(http.statusCode) for \(partialURL.lastPathComponent)."
                    ))
                    return
                }
            }

            let fileManager = FileManager.default
            do {
                let attrs = try fileManager.attributesOfItem(atPath: location.path)
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                if size > expectedBytes {
                    recordFailure(ModelStoreError.sizeMismatch(
                        modelID: "",
                        file: partialURL.lastPathComponent,
                        expected: expectedBytes,
                        actual: size
                    ))
                    return
                }
                let parent = partialURL.deletingLastPathComponent()
                try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
                if fileManager.fileExists(atPath: partialURL.path) {
                    try fileManager.removeItem(at: partialURL)
                }
                do {
                    try fileManager.moveItem(at: location, to: partialURL)
                } catch {
                    try fileManager.copyItem(at: location, to: partialURL)
                    try? fileManager.removeItem(at: location)
                }
                state.withLock {
                    $0.downloadedFileMoved = true
                    $0.bytesReceived = size
                }
                onProgress(ModelDownloadProgress(bytesReceived: size, totalBytesExpected: expectedBytes))
            } catch {
                recordFailure(ModelStoreError.ioFailed(
                    "Could not save downloaded file to \(ModelStore.redactedPath(partialURL)): \(error.localizedDescription)"
                ))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let completion: (
                continuation: CheckedContinuation<AttemptOutcome, Error>?,
                restart: Bool,
                recordedFailure: Error?,
                wasCancelled: Bool,
                wasPaused: Bool,
                moved: Bool,
                bytesReceived: Int64
            ) = state.withLock { state in
                guard !state.finished, let continuation = state.continuation else {
                    return (nil, false, nil, false, false, false, state.bytesReceived)
                }
                state.finished = true
                state.continuation = nil
                return (
                    continuation,
                    state.shouldRestartFromZero,
                    state.failure,
                    state.cancelledByCaller,
                    state.pausedByCaller,
                    state.downloadedFileMoved,
                    state.bytesReceived
                )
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
                if !completion.wasPaused,
                   let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data,
                   !resumeData.isEmpty {
                    onUnexpectedResumeData(resumeData, completion.bytesReceived)
                }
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
            guard completion.moved else {
                continuation.resume(throwing: ModelStoreError.downloadFailed(
                    modelID: "",
                    reason: "Download completed without delivering file data for \(partialURL.lastPathComponent)."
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
    }
}
