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

    private struct MatchKey: Hashable {
        let rendering: String
        let input: InputProfile
    }

    private let byteLimit: Int
    private let open: Open
    private let lock = NSLock()
    private var entries: [Entry] = []
    private var developments: [PreviewCache.Key: Development] = [:]
    private var generation = 0
    private var matches: [MatchKey: CameraColourMatch] = [:]
    private var isMatching = false
    private let queue = DispatchQueue(label: "lutty.preview.ahead", qos: .userInitiated, attributes: .concurrent)
    private var near: Set<Request> = []
    private var waiting: [Request] = []
    private var preparing: Set<Request> = []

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
            var bytes = entries.reduce(0) { $0 + $1.bytes }
            while bytes > byteLimit, entries.count > Self.minimumEntryCount {
                bytes -= entries.remove(at: entries.dropLast().firstIndex { !near.contains($0.request) } ?? 0).bytes
            }
        }
        if StillPreview.isRaw(request.url) { learnColours(of: request, exact: preview, using: engine) }
        return preview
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
    public func prepare(_ requests: [Request], keeping current: Request? = nil, using engine: GradeEngine) {
        lock.withLock {
            near = Set(requests)
            if let current { near.insert(current) }
            waiting = requests.filter { StillPreview.canReduce($0.url) && !preparing.contains($0) }
        }
        for _ in 0..<Self.preparedAtOnce { prepareNext(using: engine) }
    }

    /// Starts nothing more. What is in memory stays, and one that is under way finishes.
    public func stopPreparing() {
        lock.withLock { waiting.removeAll() }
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
    public func provisional(_ request: Request) -> StillPreview? {
        let isRaw = StillPreview.isRaw(request.url)
        guard !isRaw || request.lensCorrection, StillPreview.canReduce(request.url),
              !isRaw || lock.withLock({ matches.keys.contains { $0.input == request.input } }) else { return nil }
        let properties = PictureMetadata.stillProperties(for: request.url)
        guard let full = properties.size, let size = StillPreview.reducedSize(of: full, raw: isRaw), !Task.isCancelled,
              let picture = CameraPicture.read(request.url), let placed = picture.placed(at: size) else { return nil }
        var image = placed
        if isRaw {
            guard let rendering = picture.rendering,
                  let match = lock.withLock({ matches[MatchKey(rendering: rendering, input: request.input)] }),
                  let matched = match.apply(to: placed) else { return nil }
            image = matched
        }
        return StillPreview(image: image, fullSize: full, focalLength35: properties.focalLength35)
    }

    /// `provisional`, read on another thread and waited for no longer than `limit`. One that takes longer goes to `late`.
    public func provisional(_ request: Request, within limit: DispatchTimeInterval,
                            late: @escaping @MainActor @Sendable (StillPreview) -> Void) -> StillPreview? {
        let read = DispatchSemaphore(value: 0)
        // The picture once it is read, and whether the caller has stopped waiting for it.
        let state = OSAllocatedUnfairLock<(picture: StillPreview?, isLate: Bool)>(initialState: (nil, false))
        DispatchQueue.global(qos: .userInteractive).async { [self] in
            let picture = autoreleasepool { provisional(request) }
            let isLate = state.withLock { state in
                state.picture = picture
                return state.isLate
            }
            read.signal()
            if isLate, let picture { Task { @MainActor in late(picture) } }
        }
        _ = read.wait(timeout: .now() + limit)
        return state.withLock { state in
            state.isLate = state.picture == nil
            return state.picture
        }
    }

    /// Measures the camera's colours against `exact`, for the next photos of the shoot. One at a time: when photos arrive
    /// faster than that, the newest one measured is near enough.
    private func learnColours(of request: Request, exact: StillPreview, using engine: GradeEngine) {
        guard request.lensCorrection, lock.withLock({ () -> Bool in
            guard !isMatching else { return false }
            isMatching = true
            return true
        }) else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            autoreleasepool {
                let picture = CameraPicture.read(request.url)
                let placed = picture?.placed(at: exact.image.extent.size)
                let aligned = exact.image.transformed(by: CGAffineTransform(translationX: -exact.image.extent.minX,
                                                                            y: -exact.image.extent.minY))
                let match = placed.flatMap { CameraColourMatch(camera: $0, exact: aligned, using: engine) }
                self?.lock.withLock {
                    self?.isMatching = false
                    // One that could not be measured, such as a black frame, says nothing about the next.
                    if let match, let rendering = picture?.rendering {
                        self?.matches[MatchKey(rendering: rendering, input: request.input)] = match
                    }
                }
            }
        }
    }
}
