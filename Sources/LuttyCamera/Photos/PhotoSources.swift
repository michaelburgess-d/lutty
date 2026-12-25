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
public enum PhotosAccess: Sendable {
    case allowed, refused, notAsked

    /// Shows nothing to the person.
    public static func current() -> PhotosAccess {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized, .limited: .allowed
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

/// Apple Photos and an iPhone on a cable, or what stands in for them. Making a roll asks for nothing yet.
public struct PhotoSources: Sendable {
    public var access: @Sendable () -> PhotosAccess
    public var requestAccess: @Sendable () async -> PhotosAccess
    /// The newest `limit` photos and clips in Photos.
    public var photos: @Sendable (_ limit: Int) -> any CameraRoll
    public var iPhone: @Sendable () -> any CameraRoll

    static let real = PhotoSources(access: { PhotosAccess.current() }, requestAccess: { await PhotosAccess.request() },
                                   photos: { PhotosRoll(limit: $0) }, iPhone: { PhoneRoll() })

    /// One made-up roll for both. The oldest photo is only in iCloud. With `isRefused`, Photos may not be read and the
    /// iPhone is locked.
    static func pretend(isRefused: Bool, stock: @escaping @Sendable () -> [SimulatedCamera.Stock]) -> PhotoSources {
        PhotoSources(access: { isRefused ? .refused : .allowed }, requestAccess: { isRefused ? .refused : .allowed },
                     photos: { PretendPhotosRoll(stock(), limit: $0, problem: isRefused ? .notAllowed : nil, hasCloud: true) },
                     iPhone: { PretendPhotosRoll(stock(), problem: isRefused ? .phoneLocked : nil) })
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
    private let stock: [SimulatedCamera.Stock]
    private let problem: PhotosError?
    /// The items that have to be downloaded first.
    private let inCloud: OSAllocatedUnfairLock<Set<RollItem.ID>>

    init(_ stock: [SimulatedCamera.Stock], limit: Int = .max, problem: PhotosError?, hasCloud: Bool = false) {
        let sorted = stock.sorted { $0.item.taken > $1.item.taken }
        self.stock = Array(sorted.prefix(limit))
        self.problem = problem
        let oldest = hasCloud ? sorted.last { $0.item.kind == .photo } : nil
        inCloud = OSAllocatedUnfairLock(initialState: Set([oldest?.item.id].compactMap { $0 }))
    }

    func items() -> AsyncThrowingStream<[RollItem], any Error> {
        AsyncThrowingStream { continuation in
            if let problem { return continuation.finish(throwing: problem) }
            continuation.yield(stock.map(\.item))
            continuation.finish()
        }
    }

    private func find(_ item: RollItem) throws -> SimulatedCamera.Stock {
        guard let found = stock.first(where: { $0.item.id == item.id }) else { throw PhotosError.missing(item.name) }
        return found
    }

    func needsDownload(_ item: RollItem) async -> Bool { inCloud.withLock { $0.contains(item.id) } }

    func preview(_ item: RollItem, _ size: RollPreview, _ urgency: RollUrgency) async throws -> Data {
        guard let file = RollFile.quick.choose(from: try find(item).files, kind: { $0.kind }).first else { throw PhotosError.unreadable(item.name) }
        let isSmall = await needsDownload(item)
        let screen = file.kind == .movie ? try await CardPreview.screen(clip: file.url)
            : try await offThread { try CardPreview.screen(photo: file.url) }
        guard size == .tile || isSmall else { return screen }
        return try await offThread { try CardPreview.reduce(screen, to: CardPreview.tileSize, name: item.name) }
    }

    func files(_ item: RollItem, _ which: RollFile, progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        let files = which.choose(from: try find(item).files, kind: { $0.kind })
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
