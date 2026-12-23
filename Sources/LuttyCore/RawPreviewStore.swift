import CoreImage
import Foundation
import LuttyMLRuntime
import os

/// Reduced previews of large photos, shared by the viewer, Multi, Cull and the pictures prepared ahead. Callers that ask
/// for one picture at the same time share one development. When the store passes its byte limit it drops pictures that
/// are no longer near the one in view first, then the least recently used.
public final class RawPreviewStore: @unchecked Sendable {
    package typealias Open = @Sendable (_ url: URL, _ engine: GradeEngine, _ lensCorrection: Bool,
                                        _ input: InputProfile) throws -> StillPreview

    /// One picture and the settings it is developed with.
    public struct Request: Hashable, Sendable {
        public let url: URL
        public let lensCorrection: Bool
        public let input: InputProfile

        public init(_ url: URL, lensCorrection: Bool = true, input: InputProfile = .display) {
            self.url = url
            self.lensCorrection = lensCorrection
            // The others mean nothing to a still.
            self.input = input == .cameraRaw && StillPreview.isRaw(url) ? .cameraRaw : .display
        }
    }

    /// The current picture and one neighbour stay whatever they weigh.
    static let minimumEntryCount = 2
    /// Bytes of one reduced preview of the usual 3:2 shape.
    private static let typicalBytes = Int(GradeEngine.rawPreviewLongEdge * GradeEngine.rawPreviewLongEdge * 2 / 3) * 8
    /// Two at once keep the processor busy without holding up the picture in view.
    private static let preparedAtOnce = 2

    private final class Development: @unchecked Sendable {
        /// Held by the caller that develops, so its waiters lend it their priority.
        let lock = OSAllocatedUnfairLock()
        /// Guarded by the store's lock.
        var users = 0
    }

    private struct Entry {
        let key: PreviewCache.Key
        let request: Request
        let preview: StillPreview
        let bytes: Int
    }

    /// The camera's own picture of a photo that is not developed yet.
    private struct Early {
        let key: PreviewCache.Key
        let preview: StillPreview
        let bytes: Int
    }

    /// What `provisional(_:within:late:)` found.
    public enum Provisional: Sendable {
        case ready(StillPreview)
        /// The file is slow. `late` gets the picture, if there is one.
        case reading
        /// Only the exact preview will do.
        case missing
    }

    private let byteLimit: Int
    private let open: Open
    private let lock = NSLock()
    private var entries: [Entry] = []
    private var developments: [PreviewCache.Key: Development] = [:]
    private var generation = 0
    private let colours = CameraColours.shared
    private let queue = DispatchQueue(label: "lutty.preview.ahead", qos: .userInitiated, attributes: .concurrent)
    private var near: Set<Request> = []
    /// `near` in the order it is wanted, without the picture in view.
    private var wanted: [Request] = []
    private var waiting: [Request] = []
    private var preparing: Set<Request> = []
    private let earlyQueue = DispatchQueue(label: "lutty.preview.camera", qos: .userInitiated)
    /// Only for pictures near the one in view, and within the same byte limit.
    private var early: [Request: Early] = [:]
    /// The pictures whose camera picture is still to be read, the first ones first.
    private var unread: [Request] = []
    private var isReading = false

    public convenience init() {
        self.init(byteLimit: ProcessInfo.processInfo.physicalMemory <= 8 << 30 ? 128 << 20 : 256 << 20) {
            try StillPreview.open($0, using: $1, lensCorrection: $2, input: $3)
        }
    }

    package init(byteLimit: Int, open: @escaping Open) {
        self.byteLimit = byteLimit
        self.open = open
        ModelRuntime.addMemoryPressureObserver { [weak self] event in
            guard event.contains(.warning) || event.contains(.critical) else { return }
            self?.clear()
        }
    }

    /// Reduced previews of ordinary photos that fit in memory together.
    public var capacity: Int { max(Self.minimumEntryCount, byteLimit / Self.typicalBytes) }

    public func clear() {
        lock.withLock {
            generation += 1
            entries.removeAll()
            waiting.removeAll()
            early.removeAll()
            unread.removeAll()
        }
    }

    private static func key(_ request: Request) -> PreviewCache.Key? {
        guard StillPreview.canReduce(request.url) else { return nil }
        return try? PreviewCache.Key(source: request.url, variant: "\(request.input.rawValue)|\(request.lensCorrection)",
                                     longEdge: Int(GradeEngine.rawPreviewLongEdge))
    }

    // MARK: The exact preview

    /// The preview if it is in memory. Reads only the file's date and size.
    public func ready(_ request: Request) -> StillPreview? {
        guard lock.withLock({ entries.contains { $0.request == request } }), let key = Self.key(request) else { return nil }
        return lock.withLock { cached(key) }
    }

    /// Whether someone is opening the preview now.
    public func isOpening(_ request: Request) -> Bool {
        guard let key = Self.key(request) else { return false }
        return lock.withLock { developments[key] != nil }
    }

    /// Opens a still for the viewer. Photos that open at their own size are not kept.
    public func openStill(_ request: Request, using engine: GradeEngine) throws -> StillPreview {
        guard let key = Self.key(request) else {
            return try open(request.url, engine, request.lensCorrection, request.input)
        }
        if let cached = lock.withLock({ cached(key) }) { return cached }

        let development = enter(key)
        defer { leave(development, for: key) }
        development.lock.lock()
        defer { development.lock.unlock() }
        // The previous holder stored the picture, or failed or was cancelled and leaves the work to this caller.
        let (stored, revision) = lock.withLock { (cached(key), generation) }
        if let stored { return stored }
        try Task.checkCancellation()
        let preview = try open(request.url, engine, request.lensCorrection, request.input)
        let extent = preview.image.extent.integral
        guard StillPreview.isRaw(request.url) || preview.sourceScale < 1, !extent.isEmpty, !extent.isInfinite else { return preview }
        lock.withLock {
            guard revision == generation else { return }
            entries.append(Entry(key: key, request: request, preview: preview, bytes: Int(extent.width) * Int(extent.height) * 8))
            early[request] = nil
            trim()
        }
        if StillPreview.isRaw(request.url), request.lensCorrection {
            DispatchQueue.global(qos: .utility).async { [weak self, colours] in
                let isFirst = !colours.knowsAny(for: request.input)
                autoreleasepool { colours.learn(from: request.url, input: request.input, exact: preview.image, using: engine) }
                // The next pictures could not be shown before this.
                if isFirst { self?.readEarly(again: true) }
            }
        }
        return preview
    }

    /// Keeps the pictures within the byte limit. The caller holds the lock.
    private func trim() {
        var bytes = entries.reduce(0) { $0 + $1.bytes } + early.values.reduce(0) { $0 + $1.bytes }
        while bytes > byteLimit, entries.count > Self.minimumEntryCount {
            bytes -= entries.remove(at: entries.dropLast().firstIndex { !near.contains($0.request) } ?? 0).bytes
        }
    }

    private func enter(_ key: PreviewCache.Key) -> Development {
        lock.withLock {
            let development = developments[key] ?? Development()
            development.users += 1
            developments[key] = development
            return development
        }
    }

    private func leave(_ development: Development, for key: PreviewCache.Key) {
        lock.withLock {
            development.users -= 1
            if development.users == 0 { developments[key] = nil }
        }
    }

    private func cached(_ key: PreviewCache.Key) -> StillPreview? {
        guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
        let entry = entries.remove(at: index)
        entries.append(entry)
        return entry.preview
    }

    // MARK: Pictures ahead

    /// Prepares `requests` in the background, the first ones first, and keeps them in memory longest. Each call replaces
    /// the one before: what is no longer listed is not started, and is dropped before anything that is.
    ///
    /// The camera's own pictures are read first. That takes a few milliseconds each, so someone who moves faster than
    /// photos can be developed still sees every one.
    public func prepare(_ requests: [Request], keeping current: Request? = nil, using engine: GradeEngine) {
        lock.withLock {
            near = Set(requests)
            if let current { near.insert(current) }
            waiting = requests.filter { StillPreview.canReduce($0.url) && !preparing.contains($0) }
            early = early.filter { near.contains($0.key) }
            wanted = requests
        }
        readEarly(again: true)
        for _ in 0..<Self.preparedAtOnce { prepareNext(using: engine) }
    }

    /// Starts nothing more. What is in memory stays, and one that is under way finishes.
    public func stopPreparing() {
        lock.withLock {
            waiting.removeAll()
            unread.removeAll()
        }
    }

    /// Reads the camera's pictures of what is near, one after the other. `again` starts from the first one.
    private func readEarly(again: Bool = false) {
        let next = lock.withLock { () -> (request: Request, generation: Int)? in
            if again { unread = wanted.filter { StillPreview.canReduce($0.url) } }
            guard again ? !isReading : true else { return nil }
            unread.removeAll { request in early[request] != nil || entries.contains { $0.request == request } }
            isReading = !unread.isEmpty
            return isReading ? (unread.removeFirst(), generation) : nil
        }
        guard let next else { return }
        earlyQueue.async { [weak self] in
            guard let self else { return }
            if let read = autoreleasepool(invoking: { self.readProvisional(next.request) }) {
                lock.withLock {
                    guard next.generation == generation, near.contains(next.request),
                          !entries.contains(where: { $0.request == next.request }) else { return }
                    early[next.request] = read
                    trim()
                }
            }
            readEarly()
        }
    }

    private func prepareNext(using engine: GradeEngine) {
        let next = lock.withLock { () -> Request? in
            guard preparing.count < Self.preparedAtOnce, !waiting.isEmpty else { return nil }
            let next = waiting.removeFirst()
            preparing.insert(next)
            return next
        }
        guard let next else { return }
        queue.async { [weak self] in
            autoreleasepool { _ = try? self?.openStill(next, using: engine) }
            _ = self?.lock.withLock { self?.preparing.remove(next) }
            self?.prepareNext(using: engine)
        }
    }

    // MARK: The camera's own picture

    /// The picture the camera put inside a photo, in the place and colours of the exact preview, for showing until that
    /// is ready. Nil when there is none, or when it would visibly change on the way to the exact one.
    ///
    /// For a JPEG or HEIF the two have the same colours. macOS develops a RAW differently from the camera, so its picture
    /// goes through a `CameraColourMatch` measured on an earlier photo, and the first photo of a shoot waits for the
    /// exact one. The camera always corrects the lens, so a RAW with that turned off waits as well.
    public func provisional(_ request: Request) -> StillPreview? { readyProvisional(request) ?? readProvisional(request)?.preview }

    /// The camera's picture if it was read ahead. Reads only the file's date and size.
    private func readyProvisional(_ request: Request) -> StillPreview? {
        guard let known = lock.withLock({ early[request] }), known.key == Self.key(request) else { return nil }
        return known.preview
    }

    /// Whether there can be a picture to show, as far as is known without reading the file.
    private func mayHaveProvisional(_ request: Request) -> Bool {
        guard StillPreview.canReduce(request.url) else { return false }
        return !StillPreview.isRaw(request.url) || request.lensCorrection && colours.knowsAny(for: request.input)
    }

    private func readProvisional(_ request: Request) -> Early? {
        guard mayHaveProvisional(request), let key = Self.key(request) else { return nil }
        let isRaw = StillPreview.isRaw(request.url)
        let properties = PictureMetadata.stillProperties(for: request.url)
        guard let full = properties.size, let size = StillPreview.reducedSize(of: full, raw: isRaw), !Task.isCancelled,
              let picture = CameraPicture.read(request.url), let placed = picture.placed(at: size) else { return nil }
        var image = placed
        if isRaw {
            guard let rendering = picture.rendering,
                  let match = colours.match(for: rendering, input: request.input),
                  let matched = match.apply(to: placed) else { return nil }
            image = matched
        }
        return Early(key: key, preview: StillPreview(image: image, fullSize: full, focalLength35: properties.focalLength35),
                     bytes: picture.bytes)
    }

    /// `provisional`, read on another thread and waited for no longer than `limit`. One that takes longer goes to `late`.
    public func provisional(_ request: Request, within limit: DispatchTimeInterval,
                            late: @escaping @MainActor @Sendable (StillPreview) -> Void) -> Provisional {
        if let known = readyProvisional(request) { return .ready(known) }
        guard mayHaveProvisional(request) else { return .missing }
        let read = DispatchSemaphore(value: 0)
        // The picture once it is read, and whether the caller has stopped waiting for it.
        let state = OSAllocatedUnfairLock<(picture: StillPreview?, isRead: Bool, isLate: Bool)>(initialState: (nil, false, false))
        DispatchQueue.global(qos: .userInteractive).async { [self] in
            let picture = autoreleasepool { readProvisional(request)?.preview }
            let isLate = state.withLock { state in
                state.picture = picture
                state.isRead = true
                return state.isLate
            }
            read.signal()
            if isLate, let picture { Task { @MainActor in late(picture) } }
        }
        _ = read.wait(timeout: .now() + limit)
        return state.withLock { state in
            state.isLate = !state.isRead
            return state.picture.map(Provisional.ready) ?? (state.isRead ? .missing : .reading)
        }
    }
}
