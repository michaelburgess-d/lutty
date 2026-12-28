import Foundation
import LuttyFoundation
import os
import Photos

/// Why Apple Photos or an iPhone did not give Lutty what it asked for.
public enum PhotosError: LocalizedError, Equatable, Sendable {
    case notAllowed
    /// It was there when Photos was listed.
    case missing(String)
    /// Only in iCloud, and it did not arrive.
    case offline(String)
    case unreadable(String)
    case noPhone
    /// Locked, or this Mac is not trusted yet.
    case phoneLocked
    case phoneGone
    case phone(String)

    /// Something to do on the iPhone. Lutty can carry on by itself afterwards.
    public var isWaitingForPhone: Bool { self == .noPhone || self == .phoneLocked || self == .phoneGone }

    public var errorDescription: String? {
        switch self {
        case .notAllowed: "Lutty is not allowed to read Photos. Turn it on in System Settings › Privacy & Security › Photos."
        case .missing(let name): "\(name) is no longer in Photos."
        case .offline(let name): "\(name) is in iCloud and did not arrive. Check the internet connection, then try again."
        case .unreadable(let name): "Photos could not hand over \(name). Open it in Photos, then try again."
        case .noPhone: "No iPhone found. Connect it with a cable that carries data, unlock it and tap Trust."
        case .phoneLocked: "Unlock your iPhone and tap Trust."
        case .phoneGone: "The iPhone was disconnected."
        case .phone(let reason): reason
        }
    }
}

/// Whether this program may read Apple Photos.
public enum PhotosAccess: Equatable, Sendable {
    case allowed, limited, refused, notAsked

    /// True when Photos lets Lutty read at least some items.
    public var canRead: Bool { self == .allowed || self == .limited }

    /// Shows nothing to the person.
    public static func current() -> PhotosAccess {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: .allowed
        case .limited: .limited
        case .notDetermined: .notAsked
        case .denied, .restricted: .refused
        @unknown default: .refused
        }
    }

    /// Asks the person once. macOS ends a program that gives no reason for reading Photos in its `Info.plist`, so the
    /// command line asks from a process of its own.
    public static func request(within limit: Duration = .seconds(300)) async -> PhotosAccess {
        guard current() == .notAsked else { return current() }
        let gate = CancellableContinuationGate<Void>()
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in gate.resolve(.success(())) }
        try? await gate.wait(within: limit, or: PhotosError.notAllowed)
        return current()
    }
}

/// Filters applied when listing Apple Photos so large libraries skip unrelated assets early.
public struct PhotosQuery: Sendable {
    public var limit: Int
    public var kind: RollItem.Kind?
    public var since: CameraClock?
    /// Real UTC floor compared against each asset's own creation date (immune to timezone/DST shifts).
    public var sinceDate: Date?

    public init(limit: Int = 500, kind: RollItem.Kind? = nil, since: CameraClock? = nil, sinceDate: Date? = nil) {
        self.limit = limit
        self.kind = kind
        self.since = since
        self.sinceDate = sinceDate
    }
}

/// Apple Photos and an iPhone on a cable, or what stands in for them. Making a roll asks for nothing yet.
public struct PhotoSources: Sendable {
    public var access: @Sendable () -> PhotosAccess
    public var requestAccess: @Sendable () async -> PhotosAccess
    /// The newest photos and clips in Photos matching the query.
    public var photos: @Sendable (PhotosQuery) -> any CameraRoll
    public var iPhone: @Sendable () -> any CameraRoll
    /// True when an iPhone is connected by USB right now. Never opens a session.
    public var isPhoneAvailable: @Sendable () -> Bool
    /// Fires when Apple Photos changes. Registers with Photos only when permission has already been granted.
    public var photosChanges: @Sendable () -> AsyncStream<Void>
    /// Fires when an iPhone connects or disconnects on USB, starting with the current state. Opens no session.
    public var phoneConnections: @Sendable () -> AsyncStream<Bool>

    public init(
        access: @escaping @Sendable () -> PhotosAccess,
        requestAccess: @escaping @Sendable () async -> PhotosAccess,
        photos: @escaping @Sendable (PhotosQuery) -> any CameraRoll,
        iPhone: @escaping @Sendable () -> any CameraRoll,
        isPhoneAvailable: @escaping @Sendable () -> Bool,
        photosChanges: @escaping @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } },
        phoneConnections: @escaping @Sendable () -> AsyncStream<Bool> = { AsyncStream { $0.finish() } }
    ) {
        self.access = access
        self.requestAccess = requestAccess
        self.photos = photos
        self.iPhone = iPhone
        self.isPhoneAvailable = isPhoneAvailable
        self.photosChanges = photosChanges
        self.phoneConnections = phoneConnections
    }

    static let real = PhotoSources(access: { PhotosAccess.current() }, requestAccess: { await PhotosAccess.request() },
                                   photos: { PhotosRoll(limit: $0.limit, kind: $0.kind, since: $0.since, sinceDate: $0.sinceDate) },
                                   iPhone: { PhoneRoll() },
                                   isPhoneAvailable: { ImageCaptureConnector.shared.hasPhone },
                                   photosChanges: { PhotosLibraryChangeObserver.stream() },
                                   phoneConnections: { ImageCaptureConnector.shared.phoneAvailability() })

    /// One made-up roll for both. The oldest photo is only in iCloud. With `.refused`, Photos may not be read and the
    /// iPhone is locked.
    static func pretend(access: PhotosAccess, stock: @escaping @Sendable () -> [SimulatedCamera.Stock]) -> PhotoSources {
        let isBlocked = !access.canRead
        return PhotoSources(
            access: { access },
            requestAccess: { access },
            photos: { PretendPhotosRoll(stock(), query: $0, problem: isBlocked ? .notAllowed : nil, hasCloud: true) },
            iPhone: { PretendPhotosRoll(stock(), query: .init(limit: .max), problem: access == .refused ? .phoneLocked : nil) },
            isPhoneAvailable: { access != .refused },
            photosChanges: { AsyncStream { _ in } },
            phoneConnections: {
                AsyncStream { continuation in
                    continuation.yield(access != .refused)
                }
            }
        )
    }

    /// Turns a photo or clip filename stem into a safe, source-independent name (stripping iOS's `IMG_E` edit prefix).
    static func cleanStem(_ raw: String) -> String {
        let base = raw.hasPrefix("IMG_E") ? "IMG_\(raw.dropFirst(5))" : raw
        return base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    }
}

extension CameraClock {
    /// Whole-second local clock from a `Date`, shared by `PhotosRoll` and `PhoneRoll` so the same picture gets the same ID.
    init(photoDate date: Date, zone: TimeZone = .current) {
        let seconds = floor(date.timeIntervalSince1970)
        let whole = Date(timeIntervalSince1970: seconds)
        let local = max(0, seconds + Double(zone.secondsFromGMT(for: whole)))
        self.init(milliseconds: UInt64(local) * 1000)
    }
}

extension CancellableContinuationGate {
    /// Waits no longer than `limit`, because Photos and ImageCaptureCore sometimes never call back.
    func wait(within limit: Duration, or late: any Error) async throws -> Value {
        let alarm = Task { [weak self] in
            try await Task.sleep(for: limit)
            self?.resolve(.failure(late))
        }
        defer { alarm.cancel() }
        return try await withTaskCancellationHandler { try await wait() } onCancel: { cancel() }
    }
}

extension VerifiedCopy {
    /// A checked copy of a file from the private cache.
    static func keep(_ cached: URL, modified: Date? = nil, into folder: URL) async throws -> URL {
        var copy = try await VerifiedCopy(from: cached)
        if let modified { copy.modified = modified }
        copy.ready = cached
        return try await copy.run(into: folder).url
    }
}

/// Stands in for Photos and for an iPhone, so that no test and no screenshot reaches the person's own pictures.
final class PretendPhotosRoll: CameraRoll {
    private let listed: [RollItem]
    private let filesByID: [RollItem.ID: [(kind: CardFile.Kind, url: URL)]]
    private let problem: PhotosError?
    /// The items that have to be downloaded first.
    private let inCloud: OSAllocatedUnfairLock<Set<RollItem.ID>>

    init(_ stock: [SimulatedCamera.Stock], query: PhotosQuery = .init(limit: .max), problem: PhotosError?, hasCloud: Bool = false) {
        var full = RollIndex<[(kind: CardFile.Kind, url: URL)]>()
        full.add(stock.map { ($0.item, $0.files) })
        let oldest = hasCloud ? full.items.last { $0.kind == .photo }?.id : nil
        let filtered = full.items.filter { item in
            if let kind = query.kind, item.kind != kind { return false }
            if let since = query.since, item.taken < since { return false }
            if let sinceDate = query.sinceDate, let created = item.createdAt, created < sinceDate { return false }
            return true
        }
        listed = Array(filtered.prefix(query.limit))
        var map: [RollItem.ID: [(kind: CardFile.Kind, url: URL)]] = [:]
        for item in full.items {
            if let files = full[item.id] { map[item.id] = files }
        }
        filesByID = map
        self.problem = problem
        inCloud = OSAllocatedUnfairLock(initialState: Set([oldest].compactMap { $0 }))
    }

    func items() -> AsyncThrowingStream<[RollItem], any Error> {
        AsyncThrowingStream { continuation in
            if let problem { return continuation.finish(throwing: problem) }
            continuation.yield(listed)
            continuation.finish()
        }
    }

    private func find(_ item: RollItem) throws -> [(kind: CardFile.Kind, url: URL)] {
        guard let found = filesByID[item.id] else { throw PhotosError.missing(item.name) }
        return found
    }

    func needsDownload(_ item: RollItem) async -> Bool { inCloud.withLock { $0.contains(item.id) } }

    func preview(_ item: RollItem, _ size: RollPreview, _ urgency: RollUrgency) async throws -> Data {
        guard let file = RollFile.quick.choose(from: try find(item), kind: { $0.kind }).first else { throw PhotosError.unreadable(item.name) }
        let isSmall = await needsDownload(item)
        let screen = file.kind == .movie ? try await CardPreview.screen(clip: file.url)
            : try await offThread { try CardPreview.screen(photo: file.url) }
        guard size == .tile || isSmall else { return screen }
        return try await offThread { try CardPreview.reduce(screen, to: CardPreview.tileSize, name: item.name) }
    }

    func files(_ item: RollItem, _ which: RollFile, progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        let files = which.choose(from: try find(item), kind: { $0.kind })
        if await needsDownload(item) {
            for step in 1...4 {
                try await Task.sleep(for: .milliseconds(100))
                progress(Double(step) / 4)
            }
            inCloud.withLock { _ = $0.remove(item.id) }
        }
        progress(1)
        return files.map(\.url)
    }

    func copy(_ item: RollItem, _ which: RollFile, into folder: URL,
              progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        var copies: [URL] = []
        for file in try await files(item, which, progress: progress) { copies.append(try await VerifiedCopy.keep(file, into: folder)) }
        return copies
    }
}

/// Bridges `PHPhotoLibraryChangeObserver` to an `AsyncStream`. Registers only when permission is already granted.
private final class PhotosLibraryChangeObserver: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    private let continuation: AsyncStream<Void>.Continuation

    private init(_ continuation: AsyncStream<Void>.Continuation) {
        self.continuation = continuation
        super.init()
    }

    static func stream() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            guard PhotosAccess.current().canRead else {
                continuation.finish()
                return
            }
            let observer = PhotosLibraryChangeObserver(continuation)
            PHPhotoLibrary.shared().register(observer)
            continuation.onTermination = { _ in
                PHPhotoLibrary.shared().unregisterChangeObserver(observer)
            }
        }
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        continuation.yield(())
    }
}
