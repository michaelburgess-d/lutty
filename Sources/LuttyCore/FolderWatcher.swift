#if os(macOS)
import CoreServices
import Foundation
import os

/// Watches a local folder with macOS `FSEventStream` (`CoreServices`) for newly arrived readable media files.
///
/// Uses a single stream on a dedicated serial `DispatchQueue` (no per-directory file descriptors), normalizes
/// symlinked paths (e.g. `/var` vs `/private/var`), debounces bursts, and verifies each candidate's size and
/// `UnifyFileFingerprint` across consecutive settle polls before emitting `onNewFiles`.
public final class FolderWatcher: @unchecked Sendable {
    /// How the watcher tells the time and waits, so that a test needn't wait for real.
    public struct Timing: Sendable {
        public var now: @Sendable () -> ContinuousClock.Instant
        /// Runs the work on the queue once the time has passed, unless it is cancelled before.
        public var after: @Sendable (Duration, DispatchQueue, DispatchWorkItem) -> Void

        public init(
            now: @escaping @Sendable () -> ContinuousClock.Instant,
            after: @escaping @Sendable (Duration, DispatchQueue, DispatchWorkItem) -> Void
        ) {
            self.now = now
            self.after = after
        }

        public static let system = Timing(now: { .now }, after: { delay, queue, item in
            queue.asyncAfter(deadline: .now() + FolderWatcher.timeInterval(delay), execute: item)
        })
    }

    private static let ignoredSubfolders: Set<String> = ["lutty export", "export", "export-batch"]

    private final class CallbackContext: @unchecked Sendable {
        let handler: OSAllocatedUnfairLock<(@Sendable ([String], [FSEventStreamEventFlags]) -> Void)?>

        init(_ handler: @escaping @Sendable ([String], [FSEventStreamEventFlags]) -> Void) {
            self.handler = OSAllocatedUnfairLock(initialState: handler)
        }

        func clear() {
            handler.withLock { $0 = nil }
        }

        func invoke(paths: [String], flags: [FSEventStreamEventFlags]) {
            let current = handler.withLock { $0 }
            current?(paths, flags)
        }
    }

    private struct StreamHandle: @unchecked Sendable {
        let raw: FSEventStreamRef
    }

    private struct WorkItemHandle: @unchecked Sendable {
        let raw: DispatchWorkItem
    }

    private struct CandidateState: Sendable {
        var lastFingerprint: UnifyFileFingerprint?
        var lastCheckedAt: ContinuousClock.Instant?
        var stalledPolls: Int
    }

    private struct State: Sendable {
        var isRunning = false
        var stream: StreamHandle?
        var callbackContext: CallbackContext?
        var knownCanonicalPaths: Set<String> = []
        var pendingCandidates: [String: CandidateState] = [:]
        var needsDirectoryScan = false
        var debounceWorkItem: WorkItemHandle?
        var settleWorkItem: WorkItemHandle?
    }

    public let folder: URL
    public let includeSubfolders: Bool
    public let debounceInterval: Duration
    public let settleInterval: Duration
    public let maxSettleChecks: Int

    private let baseFolder: URL
    private let canonicalRoot: URL
    private let canonicalRootPrefix: String
    private let initialKnownURLs: [URL]?
    private let onNewFiles: @Sendable ([URL]) -> Void
    private let timing: Timing
    private let queue: DispatchQueue
    private let lifecycleLock = NSLock()
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(
        folder: URL,
        includeSubfolders: Bool = false,
        debounceInterval: Duration = .milliseconds(250),
        settleInterval: Duration = .milliseconds(150),
        maxSettleChecks: Int = 20,
        initialKnownURLs: [URL]? = nil,
        timing: Timing = .system,
        onNewFiles: @escaping @Sendable ([URL]) -> Void
    ) {
        self.folder = folder
        self.baseFolder = folder.standardizedFileURL
        let canonical = folder.resolvingSymlinksInPath().standardizedFileURL
        self.canonicalRoot = canonical
        self.canonicalRootPrefix = canonical.path.hasSuffix("/") ? canonical.path : canonical.path + "/"
        self.includeSubfolders = includeSubfolders
        self.debounceInterval = debounceInterval
        self.settleInterval = settleInterval
        self.maxSettleChecks = max(1, maxSettleChecks)
        self.initialKnownURLs = initialKnownURLs
        self.timing = timing
        self.onNewFiles = onNewFiles
        self.queue = DispatchQueue(label: "com.lutty.folder-watcher.\(UUID().uuidString)", qos: .utility)
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        state.withLock { $0.isRunning }
    }

    /// Starts observing `folder`. Safe to call more than once (subsequent calls while running are no-ops).
    @discardableResult
    public func start() -> Bool {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }

        let alreadyRunning = state.withLock { $0.isRunning }
        if alreadyRunning { return true }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonicalRoot.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }

        let seededKnown: Set<String>
        if let initialKnownURLs {
            seededKnown = Set(initialKnownURLs.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
        } else {
            let existing = (try? MediaFiles.scan(canonicalRoot, recursive: includeSubfolders)) ?? []
            seededKnown = Set(existing.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
        }

        let callbackContext = CallbackContext { [weak self] paths, flags in
            self?.handleEvents(paths: paths, flags: flags)
        }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passRetained(callbackContext).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                _ = Unmanaged<CallbackContext>.fromOpaque(pointer).retain()
                return UnsafeRawPointer(pointer)
            },
            release: { pointer in
                guard let pointer else { return }
                Unmanaged<CallbackContext>.fromOpaque(pointer).release()
            },
            copyDescription: nil
        )

        let latencySeconds = max(0.05, Self.timeInterval(debounceInterval) / 2.0)
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
        )
        let pathsToWatch = [canonicalRoot.path] as CFArray

        let streamCallback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
            guard let info, numEvents > 0 else { return }
            let box = Unmanaged<CallbackContext>.fromOpaque(info).takeUnretainedValue()
            guard let cfPaths = unsafeBitCast(eventPaths, to: CFArray.self) as? [String] else { return }
            let flagBuffer = UnsafeBufferPointer(start: eventFlags, count: numEvents)
            box.invoke(paths: cfPaths, flags: Array(flagBuffer))
        }

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            streamCallback,
            &context,
            pathsToWatch,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latencySeconds,
            flags
        ) else {
            // Balance passRetained if stream creation failed without invoking release.
            Unmanaged.passUnretained(callbackContext).release()
            return false
        }
        // Balance our initial passRetained now that FSEventStreamCreate retained context via `retain`.
        Unmanaged.passUnretained(callbackContext).release()

        FSEventStreamSetDispatchQueue(stream, queue)
        let streamHandle = StreamHandle(raw: stream)

        state.withLock { s in
            s.isRunning = true
            s.stream = streamHandle
            s.callbackContext = callbackContext
            s.knownCanonicalPaths = seededKnown
            s.pendingCandidates.removeAll()
            s.needsDirectoryScan = false
        }

        if !FSEventStreamStart(stream) {
            stopLocked()
            return false
        }
        return true
    }

    /// Stops observing `folder` and deterministically invalidates and releases the `FSEventStream`.
    public func stop() {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        stopLocked()
    }

    private func stopLocked() {
        let teardown: (
            stream: StreamHandle?,
            context: CallbackContext?,
            debounce: WorkItemHandle?,
            settle: WorkItemHandle?
        ) = state.withLock { s in
            s.isRunning = false
            let result = (s.stream, s.callbackContext, s.debounceWorkItem, s.settleWorkItem)
            s.stream = nil
            s.callbackContext = nil
            s.debounceWorkItem = nil
            s.settleWorkItem = nil
            s.pendingCandidates.removeAll()
            s.needsDirectoryScan = false
            return result
        }

        teardown.debounce?.raw.cancel()
        teardown.settle?.raw.cancel()
        teardown.context?.clear()
        if let stream = teardown.stream?.raw {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    /// Updates the set of already-known URLs (for example after an explicit rescan or import).
    public func markKnown(_ urls: [URL]) {
        let canonical = urls.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
        state.withLock { s in
            for path in canonical {
                s.knownCanonicalPaths.insert(path)
                s.pendingCandidates.removeValue(forKey: path)
            }
        }
    }

    // MARK: - Event Handling

    private func handleEvents(paths: [String], flags: [FSEventStreamEventFlags]) {
        guard state.withLock({ $0.isRunning }) else { return }

        // Perform all symlink resolution and filesystem checks outside `state` (`os_unfair_lock`)
        // so main-thread callers (`stop`, `markKnown`, `isRunning`) never block on disk I/O.
        var triggerDirectoryScan = false
        var removedPaths: [String] = []
        var candidatePaths: [String] = []

        for (index, rawPath) in paths.enumerated() {
            let flag = index < flags.count ? flags[index] : 0
            let normalized = URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().standardizedFileURL
            let path = normalized.path

            if (flag & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)) != 0
                || (flag & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)) != 0 {
                triggerDirectoryScan = true
                continue
            }

            if path == canonicalRoot.path {
                triggerDirectoryScan = true
                continue
            }

            guard let relative = relativePath(forCanonicalPath: path) else { continue }
            let components = relative.split(separator: "/", omittingEmptySubsequences: true)
            guard !components.isEmpty else { continue }
            if components.contains(where: { $0.hasPrefix(".") }) { continue }

            if !includeSubfolders && components.count > 1 { continue }
            if components.count > 1 {
                let parentDirs = components.dropLast()
                if parentDirs.contains(where: { Self.ignoredSubfolders.contains($0.lowercased()) }) {
                    continue
                }
            }

            let isDirEvent = (flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)) != 0
            if isDirEvent {
                if includeSubfolders {
                    let lastName = components.last?.lowercased() ?? ""
                    if !Self.ignoredSubfolders.contains(lastName) {
                        triggerDirectoryScan = true
                    }
                }
                continue
            }

            if !FileManager.default.fileExists(atPath: path) {
                removedPaths.append(path)
                continue
            }

            guard MediaFiles.isMedia(normalized) else { continue }
            candidatePaths.append(path)
        }

        let finalTriggerScan = triggerDirectoryScan
        let finalRemoved = removedPaths
        let finalCandidates = candidatePaths
        let shouldScheduleDebounce: Bool = state.withLock { s in
            guard s.isRunning else { return false }
            var touched = false
            if finalTriggerScan {
                s.needsDirectoryScan = true
                touched = true
            }
            for path in finalRemoved {
                s.knownCanonicalPaths.remove(path)
                s.pendingCandidates.removeValue(forKey: path)
            }
            for path in finalCandidates {
                guard !s.knownCanonicalPaths.contains(path) else { continue }
                // Fresh FSEvent activity on a pending path clears its settle fingerprint and stalled counter
                // so slow copies are never dropped prematurely and must settle cleanly after writes stop.
                s.pendingCandidates[path] = CandidateState(lastFingerprint: nil, lastCheckedAt: nil, stalledPolls: 0)
                touched = true
            }
            return touched
        }

        if shouldScheduleDebounce {
            scheduleDebounce()
        }
    }

    private func scheduleDebounce() {
        let item = DispatchWorkItem { [weak self] in
            self?.processDebounced()
        }
        let handle = WorkItemHandle(raw: item)
        let previous: WorkItemHandle? = state.withLock { s in
            guard s.isRunning else { return nil }
            let old = s.debounceWorkItem
            s.debounceWorkItem = handle
            return old
        }
        previous?.raw.cancel()
        let isStillRunning = state.withLock { $0.isRunning }
        guard isStillRunning else { return }
        timing.after(debounceInterval, queue, item)
    }

    private func processDebounced() {
        let needsScan: Bool = state.withLock { s in
            guard s.isRunning else { return false }
            s.debounceWorkItem = nil
            let scan = s.needsDirectoryScan
            s.needsDirectoryScan = false
            return scan
        }

        if needsScan {
            let discovered = (try? MediaFiles.scan(canonicalRoot, recursive: includeSubfolders)) ?? []
            let discoveredPaths = discovered.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
            state.withLock { s in
                guard s.isRunning else { return }
                for path in discoveredPaths {
                    if !s.knownCanonicalPaths.contains(path), s.pendingCandidates[path] == nil {
                        s.pendingCandidates[path] = CandidateState(lastFingerprint: nil, lastCheckedAt: nil, stalledPolls: 0)
                    }
                }
            }
        }

        evaluatePendingCandidates()
    }

    private func evaluatePendingCandidates() {
        let (snapshot, previousSettle): ([(path: String, state: CandidateState)], WorkItemHandle?) = state.withLock { s in
            guard s.isRunning else { return ([], nil) }
            let oldSettle = s.settleWorkItem
            s.settleWorkItem = nil
            return (s.pendingCandidates.map { ($0.key, $0.value) }, oldSettle)
        }
        previousSettle?.raw.cancel()
        guard !snapshot.isEmpty else { return }

        let now = timing.now()
        var readyPaths: [String] = []
        var droppedPaths: [String] = []
        var updatedCandidates: [String: CandidateState] = [:]
        var nextCheckDelay: Duration = settleInterval

        for (path, previous) in snapshot {
            // Enforce at least `settleInterval` between consecutive polls for each candidate so bursts
            // of unrelated FSEvents cannot prematurely emit half-written files or burn settle checks.
            if let lastCheckedAt = previous.lastCheckedAt {
                let elapsed = now - lastCheckedAt
                if elapsed < settleInterval {
                    updatedCandidates[path] = previous
                    let remaining = settleInterval - elapsed
                    if remaining < nextCheckDelay {
                        nextCheckDelay = remaining
                    }
                    continue
                }
            }

            let url = URL(fileURLWithPath: path)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else {
                droppedPaths.append(path)
                continue
            }
            let size = values.fileSize ?? 0
            let readable = size > 0 && FileManager.default.isReadableFile(atPath: path)
            let fingerprint = readable ? UnifyFileFingerprint.resolved(url) : nil

            if let fingerprint, let previousFingerprint = previous.lastFingerprint, fingerprint == previousFingerprint {
                readyPaths.append(path)
            } else if let fingerprint {
                // Readable file either observed for the first time or actively advancing during a slow copy:
                // reset `stalledPolls` so long copies (> 3 s) are never dropped while making progress.
                updatedCandidates[path] = CandidateState(
                    lastFingerprint: fingerprint,
                    lastCheckedAt: now,
                    stalledPolls: 0
                )
            } else {
                // Zero-byte or unreadable file: bound retries with `maxSettleChecks`.
                let nextStalledPolls = previous.stalledPolls + 1
                if nextStalledPolls >= maxSettleChecks {
                    droppedPaths.append(path)
                } else {
                    updatedCandidates[path] = CandidateState(
                        lastFingerprint: nil,
                        lastCheckedAt: now,
                        stalledPolls: nextStalledPolls
                    )
                }
            }
        }

        let finalDropped = droppedPaths
        let finalReady = readyPaths
        let finalUpdated = updatedCandidates
        let (emittedURLs, needsMoreSettle): ([URL], Bool) = state.withLock { s in
            guard s.isRunning else { return ([], false) }
            for path in finalDropped {
                s.pendingCandidates.removeValue(forKey: path)
            }
            var emitted: [URL] = []
            for path in finalReady {
                s.pendingCandidates.removeValue(forKey: path)
                if s.knownCanonicalPaths.insert(path).inserted {
                    emitted.append(publicURL(forCanonicalPath: path))
                }
            }
            for (path, candidateState) in finalUpdated {
                if !s.knownCanonicalPaths.contains(path) {
                    s.pendingCandidates[path] = candidateState
                }
            }
            return (emitted, !s.pendingCandidates.isEmpty)
        }

        if !emittedURLs.isEmpty {
            let sorted = emittedURLs.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
            onNewFiles(sorted)
        }

        if needsMoreSettle {
            scheduleSettleCheck(after: max(.milliseconds(5), nextCheckDelay))
        }
    }

    private func scheduleSettleCheck(after delay: Duration) {
        let item = DispatchWorkItem { [weak self] in
            self?.evaluatePendingCandidates()
        }
        let handle = WorkItemHandle(raw: item)
        let previous: WorkItemHandle? = state.withLock { s in
            guard s.isRunning else { return nil }
            let old = s.settleWorkItem
            s.settleWorkItem = handle
            return old
        }
        previous?.raw.cancel()
        let isStillRunning = state.withLock { $0.isRunning }
        guard isStillRunning else { return }
        timing.after(delay, queue, item)
    }

    private func relativePath(forCanonicalPath path: String) -> String? {
        guard path.hasPrefix(canonicalRootPrefix) else { return nil }
        let suffix = String(path.dropFirst(canonicalRootPrefix.count))
        return suffix.isEmpty ? nil : suffix
    }

    private func publicURL(forCanonicalPath canonicalPath: String) -> URL {
        if let relative = relativePath(forCanonicalPath: canonicalPath) {
            return baseFolder.appending(path: relative).standardizedFileURL
        }
        return URL(fileURLWithPath: canonicalPath).standardizedFileURL
    }

    private static func timeInterval(_ duration: Duration) -> TimeInterval {
        let components = duration.components
        return TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }
}
#endif
