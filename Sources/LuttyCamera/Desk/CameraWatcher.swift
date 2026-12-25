import Foundation
import os

/// A camera or card as one source sees it.
struct FoundCamera: Hashable, Sendable {
    /// Unique to this connection within its source. Never a serial number.
    var key: String
    var name: String
    var link: CameraLink
    var capabilities: SourceCapabilities = .sony

    /// "Sony A7C II" for the name the camera gives itself.
    static func displayName(_ name: String) -> String {
        switch name {
        case "": "Sony camera"
        case "ILCE-7CM2": "Sony A7C II"
        case _ where name.localizedCaseInsensitiveContains("sony"): name
        default: "Sony \(name)"
        }
    }
}

/// One way a camera can show up. It reports its complete list after every change, also when nothing is there.
protocol PresenceSource: Sendable {
    func start(_ report: @escaping @Sendable ([FoundCamera]) -> Void)
    /// True while a discovered cabled volume is still being read or retried.
    var isCheckingVolumes: Bool { get }
}

extension PresenceSource {
    var isCheckingVolumes: Bool { false }
}

/// Watches every way a camera or its card can appear. It opens no session and sends no command.
///
/// Watching starts with the first reader and lasts as long as the watcher. Keep one for the life of the process.
/// Sleep needs no special care: macOS removes and adds the devices again, so they come back as new connections.
///
/// The main run loop must be running. ImageCaptureCore reports cameras there, and without it finds none, silently.
/// An app has one, and so does a program whose `main` is async. One that ends in `dispatchMain()` does not.
public final class CameraWatcher: CameraWatching, @unchecked Sendable {
    private enum LinkKind: Hashable {
        case remote, storage, streaming, transferOnly

        init(_ link: CameraLink) {
            self = switch link {
            case .remote: .remote
            case .storage: .storage
            case .streaming: .streaming
            case .transferOnly: .transferOnly
            }
        }
    }

    private struct Entry: Hashable {
        var source: Int
        var key: String
        var kind: LinkKind
    }

    private struct State {
        var isStarted = false
        var lists: [Int: [FoundCamera]] = [:]
        var ids: [Entry: UUID] = [:]
        var readers: [UUID: AsyncStream<[CameraPresence]>.Continuation] = [:]
        var current: [CameraPresence] = []
    }

    private let sources: [any PresenceSource]
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    init(sources: [any PresenceSource]) { self.sources = sources }

    /// `connector` must be the one that sessions use, because macOS serves one camera browser per process well.
    public convenience init(connector: ImageCaptureConnector = .shared) {
        self.init(sources: [connector, CardVolumeSource(), StreamingCameraSource()])
    }

    deinit { state.withLockUnchecked { $0.readers }.values.forEach { $0.finish() } }

    public var isCheckingVolumes: Bool { sources.contains(where: \.isCheckingVolumes) }

    public func presences() -> AsyncStream<[CameraPresence]> {
        let (stream, continuation) = AsyncStream<[CameraPresence]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        continuation.onTermination = { [weak self] _ in self?.state.withLockUnchecked { $0.readers[id] = nil } }
        let starts = state.withLockUnchecked { state in
            state.readers[id] = continuation
            continuation.yield(state.current)
            defer { state.isStarted = true }
            return !state.isStarted
        }
        if starts {
            for (index, source) in sources.enumerated() {
                source.start { [weak self] in self?.receive($0, from: index) }
            }
        }
        return stream
    }

    private func receive(_ list: [FoundCamera], from source: Int) {
        state.withLockUnchecked { state in
            state.lists[source] = list
            var ids: [Entry: UUID] = [:]
            let current = sources.indices.flatMap { index in
                (state.lists[index] ?? []).map { found in
                    // A changed link kind counts as a new connection, while adding or losing a second volume on one device keeps its ID.
                    let entry = Entry(source: index, key: found.key, kind: LinkKind(found.link)), id = state.ids[entry] ?? UUID()
                    ids[entry] = id
                    return CameraPresence(id: id, name: found.name, link: found.link, capabilities: found.capabilities)
                }
            }
            state.ids = ids
            guard current != state.current else { return }
            state.current = current
            // Yielding inside the lock keeps the order. A stream's `yield` never calls back into this class.
            state.readers.values.forEach { $0.yield(current) }
        }
    }
}

/// A watcher whose list is set by hand, for tests, previews and the simulated camera.
public final class SimulatedWatcher: CameraWatching {
    private struct Source: PresenceSource {
        let report = OSAllocatedUnfairLock<(@Sendable ([FoundCamera]) -> Void)?>(initialState: nil)
        let list: OSAllocatedUnfairLock<[FoundCamera]>
        func start(_ report: @escaping @Sendable ([FoundCamera]) -> Void) {
            self.report.withLock { $0 = report }
            report(list.withLock { $0 })
        }
    }

    private let source: Source
    private let watcher: CameraWatcher

    public init(_ link: CameraLink? = nil, name: String = "Sony A7C II", capabilities: SourceCapabilities = .sony) {
        source = Source(list: .init(initialState: link.map { [FoundCamera(key: "simulated", name: name, link: $0, capabilities: capabilities)] } ?? []))
        watcher = CameraWatcher(sources: [source])
    }

    init(found: [FoundCamera]) {
        source = Source(list: .init(initialState: found))
        watcher = CameraWatcher(sources: [source])
    }

    public func presences() -> AsyncStream<[CameraPresence]> { watcher.presences() }

    /// Connects, changes or (with nil) disconnects the simulated camera.
    public func set(_ link: CameraLink?, name: String = "Sony A7C II", capabilities: SourceCapabilities = .sony) {
        let list = link.map { [FoundCamera(key: "simulated", name: name, link: $0, capabilities: capabilities)] } ?? []
        source.list.withLock { $0 = list }
        source.report.withLock { $0 }?(list)
    }
}

public extension CameraWatching {
    /// What is connected, for a caller that wants one answer. Waits up to `timeout` for the first camera, and then
    /// a moment longer, because a camera and a card reader do not report at the same time.
    ///
    /// When `stopEarly` is true, returns immediately without waiting for `grace`. When `keepWaiting` is true, waits
    /// past `grace` up to `timeout` (for example while a USB Sony camera or a cabled drone's second storage settles).
    func found(
        within timeout: Duration,
        grace: Duration = .milliseconds(600),
        stopEarly: @Sendable ([CameraPresence]) -> Bool = { _ in false },
        keepWaiting: @Sendable ([CameraPresence]) -> Bool = { _ in false }
    ) async -> [CameraPresence] {
        let latest = OSAllocatedUnfairLock<[CameraPresence]>(initialState: [])
        let stream = presences()
        let reader = Task {
            for await list in stream { latest.withLock { $0 = list } }
        }
        defer { reader.cancel() }
        let clock = ContinuousClock(), deadline = clock.now.advanced(by: timeout)
        var graceUntil: ContinuousClock.Instant?
        var wasWaiting = false
        while !Task.isCancelled {
            let current = latest.withLock { $0 }
            if stopEarly(current) { return current }
            let now = clock.now
            if !current.isEmpty, graceUntil == nil {
                graceUntil = now.advanced(by: grace)
            }
            if now >= deadline { return current }
            if let graceUntil, now >= graceUntil {
                if keepWaiting(current) {
                    wasWaiting = true
                } else if wasWaiting {
                    // Let the stream reader deliver the final update that ended the wait.
                    wasWaiting = false
                } else {
                    return current
                }
            }
            guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { return latest.withLock { $0 } }
        }
        return latest.withLock { $0 }
    }
}
