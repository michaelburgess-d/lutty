import AppKit
import Foundation
import LuttyFoundation
import os
import Photos
import UniformTypeIdentifiers

/// The newest photos and clips in Apple Photos, each as it looks there now. It only ever reads.
///
/// An edited photo is its edited version and a Live Photo is its still. Screenshots, screen recordings and hidden items
/// are left out. What is only in iCloud shows its small picture, and is downloaded once its file is asked for.
public final class PhotosRoll: CameraRoll {
    /// The one file that stands for an item.
    private struct Found: @unchecked Sendable {
        var resource: PHAssetResource
        var title: String
        var fileName: String
        /// Changes when the photo is edited, so an older copy is never taken for it.
        var key: String
        var created: Date?
    }

    private struct Picture: @unchecked Sendable {
        var image: CGImage
        /// False for the small stand-in that is on this Mac while the rest is in iCloud.
        var isFinal: Bool
    }

    private static let firstBatch = 40
    private static let largestBatch = 1024

    private let limit: Int
    private let cache: RollFileCache
    /// The local identifier of each item.
    private let index = OSAllocatedUnfairLock(initialState: RollIndex<String>())
    private let gate = PreviewGate(slots: 6)
    private let previews = PreviewMemory()

    /// `PhotosAccess` must be allowed before `items()` is read. It never asks by itself.
    public init(limit: Int = 500, cache: RollFileCache = .standard) {
        self.limit = limit
        self.cache = cache
    }

    // MARK: Listing

    public func items() -> AsyncThrowingStream<[RollItem], any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let isStopped = OSAllocatedUnfairLock(initialState: false)
            continuation.onTermination = { _ in isStopped.withLock { $0 = true } }
            // Photos answers from its database, which takes a while for a large library.
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                list(to: continuation) { isStopped.withLock { $0 } }
            }
        }
    }

    private func list(to continuation: AsyncThrowingStream<[RollItem], any Error>.Continuation, isStopped: () -> Bool) {
        guard PhotosAccess.current() == .allowed else { return continuation.finish(throwing: PhotosError.notAllowed) }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        // Neither shared albums nor what came from iTunes.
        options.includeAssetSourceTypes = .typeUserLibrary
        let assets = PHAsset.fetchAssets(with: options)
        var found = RollIndex<String>(), batch: [(item: RollItem, shot: String)] = []
        var place = 0, count = 0, size = Self.firstBatch
        func publish() {
            found.add(batch)
            batch = []
            let list = found
            index.withLock { $0 = list }
            continuation.yield(list.items)
        }
        while place < assets.count, count < limit, !isStopped() {
            autoreleasepool {
                let asset = assets.object(at: place)
                guard let item = Self.item(asset) else { return }
                batch.append((item, asset.localIdentifier))
                count += 1
            }
            place += 1
            if batch.count >= size {
                publish()
                size = min(size * 4, Self.largestBatch)
            }
        }
        if !batch.isEmpty || found.items.isEmpty { publish() }
        continuation.finish()
    }

    /// Nil for what Lutty leaves out.
    private static func item(_ asset: PHAsset) -> RollItem? {
        let isClip = asset.mediaType == .video
        guard isClip || asset.mediaType == .image, asset.mediaSubtypes.isDisjoint(with: [.photoScreenshot, .videoScreenRecording]) else { return nil }
        let resources = PHAssetResource.assetResources(for: asset)
        guard let current = current(resources, isClip: isClip) else { return nil }
        let name = title(resources, isClip: isClip) ?? "Photo"
        let taken = CameraClock(fileDate: asset.creationDate ?? asset.modificationDate ?? .distantPast)
        let isRAW = !isClip && UTType(current.uniformTypeIdentifier)?.conforms(to: .rawImage) == true
        return RollItem(id: RollItem.id(name: name, taken: taken), name: name, kind: isClip ? .clip : .photo, taken: taken,
                        hasRAW: isRAW, hasJPEG: !isClip && !isRAW)
    }

    /// The file with every edit in it, else the original. Never the short clip of a Live Photo.
    private static func current(_ resources: [PHAssetResource], isClip: Bool) -> PHAssetResource? {
        let wanted: [PHAssetResourceType] = isClip ? [.fullSizeVideo, .video] : [.fullSizePhoto, .photo, .alternatePhoto]
        return wanted.lazy.compactMap { type in resources.first { $0.type == type } }.first
    }

    /// The name the camera gave it. Photos calls every edited file "FullSizeRender".
    private static func title(_ resources: [PHAssetResource], isClip: Bool) -> String? {
        let original = resources.first { $0.type == (isClip ? .video : .photo) } ?? current(resources, isClip: isClip)
        let stem = original.map { ($0.originalFilename as NSString).deletingPathExtension } ?? ""
        let safe = stem.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return safe.isEmpty ? nil : safe
    }

    // MARK: Finding

    /// The photo as it is now. It may have been edited or deleted since it was listed.
    private func asset(for item: RollItem) throws -> PHAsset {
        guard let identifier = index.withLock({ $0[item.id] }), let asset = Self.asset(identifier) else { throw PhotosError.missing(item.name) }
        return asset
    }

    /// Photos knows an item by an identifier of its own on each Mac. A photo that Lutty Snap shares comes with an iCloud
    /// identifier instead, which `PHPhotoLibrary.localIdentifierMappings(for:)` turns into this one.
    private static func asset(_ identifier: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject
    }

    private func find(_ item: RollItem) async throws -> Found {
        try await offThread { [self] in
            let asset = try self.asset(for: item), isClip = asset.mediaType == .video
            guard let resource = Self.current(PHAssetResource.assetResources(for: asset), isClip: isClip) else {
                throw PhotosError.unreadable(item.name)
            }
            let known = (resource.originalFilename as NSString).pathExtension
            let suffix = known.isEmpty ? UTType(resource.uniformTypeIdentifier)?.preferredFilenameExtension ?? (isClip ? "mov" : "jpg") : known
            let version = Int((asset.modificationDate ?? .distantPast).timeIntervalSince1970 * 1000)
            return Found(resource: resource, title: item.name, fileName: "\(item.name).\(suffix)",
                         key: "\(asset.localIdentifier)-\(version)", created: asset.creationDate)
        }
    }

    // MARK: Small pictures

    public func preview(_ item: RollItem, _ size: RollPreview, _ urgency: RollUrgency) async throws -> Data {
        if let known = previews[item.id, size] { return known }
        return try await gate.run(size, urgency) {
            if let known = previews[item.id, size] { return known }
            let asset = try await offThread { [self] in try self.asset(for: item) }
            let picture = try await Self.picture(of: asset, side: size == .tile ? CardPreview.tileSize : CardPreview.screenSize, title: item.name)
            // Judged by its small stand-in, a sharp photo would count as blurred.
            if !picture.isFinal, urgency == .background { throw PhotosError.offline(item.name) }
            let data = try await offThread { try CardPreview.encode(picture.image) }
            if picture.isFinal, urgency != .background { previews[item.id, size] = data }
            return data
        }
    }

    /// The best picture that is on this Mac. Nothing is downloaded for it.
    private static func picture(of asset: PHAsset, side: Int, title: String) async throws -> Picture {
        let options = PHImageRequestOptions()
        // Photos calls back with a draft first, and later once more. Without internet the second call may bring nothing.
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        let gate = CancellableContinuationGate<Picture>(), draft = OSAllocatedUnfairLock<Picture?>(initialState: nil)
        let request = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: side, height: side),
                                                            contentMode: .aspectFit, options: options) { image, info in
            let isDraft = info?[PHImageResultIsDegradedKey] as? Bool ?? false
            let isInCloud = info?[PHImageResultIsInCloudKey] as? Bool ?? false
            if let image = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let picture = Picture(image: image, isFinal: !isDraft)
                if isDraft, !isInCloud { draft.withLock { $0 = picture } } else { gate.resolve(.success(picture)) }
            } else if !isDraft {
                if let picture = draft.withLock({ $0 }) { gate.resolve(.success(picture)) } else {
                    gate.resolve(.failure(PhotosError.offline(title)))
                }
            }
        }
        do { return try await gate.wait(within: .seconds(5), or: PhotosError.unreadable(title)) } catch {
            PHImageManager.default().cancelImageRequest(request)
            if !(error is CancellationError), let picture = draft.withLock({ $0 }) { return picture }
            throw error
        }
    }

    // MARK: Files

    public func needsDownload(_ item: RollItem) async -> Bool {
        guard let found = try? await find(item), cache.existing(found.key, name: found.fileName, size: nil) == nil else { return false }
        // Photos has no question for this. It either starts to hand the file over, or says that it needs the network.
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        let gate = CancellableContinuationGate<Bool>()
        let request = PHAssetResourceManager.default().requestData(for: found.resource, options: options) { _ in
            gate.resolve(.success(false))
        } completionHandler: { error in
            gate.resolve(.success(error != nil))
        }
        let answer = try? await gate.wait(within: .seconds(5), or: PhotosError.unreadable(item.name))
        PHAssetResourceManager.default().cancelDataRequest(request)
        return answer ?? true
    }

    /// There is one file for each item, so `which` makes no difference.
    public func files(_ item: RollItem, _ which: RollFile, progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        [try await fetch(try await find(item), progress: progress)]
    }

    public func copy(_ item: RollItem, _ which: RollFile, into folder: URL,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        let found = try await find(item)
        return [try await VerifiedCopy.keep(try await fetch(found, progress: progress), modified: found.created, into: folder)]
    }

    private func fetch(_ found: Found, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let url = try await cache.file(found.key, name: found.fileName, size: nil) { folder in
            let url = folder.appending(path: found.fileName)
            try await Self.download(found, to: url, progress: progress)
            return url
        }
        progress(1)
        return url
    }

    /// Writes the file as Photos hands it over, from this Mac or from iCloud, and gives it its name once it is complete.
    private static func download(_ found: Found, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let unfinished = url.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).lutty-part")
        let file = try IncomingFile(unfinished, title: found.title)
        defer {
            file.close()
            try? FileManager.default.removeItem(at: unfinished)
        }
        let gate = CancellableContinuationGate<Void>()
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        options.progressHandler = { part in
            file.touch()
            progress(part)
        }
        let request = PHAssetResourceManager.default().requestData(for: found.resource, options: options) { data in
            do { try file.append(data) } catch { gate.resolve(.failure(error)) }
        } completionHandler: { error in
            if let error { gate.resolve(.failure(failure(error, found.title))) } else { gate.resolve(.success(())) }
        }
        // A large clip may take many minutes, so only silence has a limit.
        let watch = Task {
            while file.silence < .seconds(60) { try await Task.sleep(for: .seconds(1)) }
            gate.resolve(.failure(PhotosError.offline(found.title)))
        }
        defer { watch.cancel() }
        do {
            try await withTaskCancellationHandler { try await gate.wait() } onCancel: { gate.cancel() }
        } catch {
            PHAssetResourceManager.default().cancelDataRequest(request)
            throw error
        }
        file.close()
        do { try FileManager.default.moveItem(at: unfinished, to: url) } catch { throw IncomingFile.failure(found.title) }
    }

    private static func failure(_ error: any Error, _ title: String) -> PhotosError {
        let error = error as NSError
        LuttyLog.library.error("Photos did not hand over a file: \(error.domain, privacy: .public) \(error.code, privacy: .public)")
        guard error.domain == PHPhotosErrorDomain else { return .unreadable(title) }
        return switch error.code {
        // Network access required, and a network error.
        case 3164, 3169: .offline(title)
        // Access refused, by the person or by a restriction.
        case 3310, 3311: .notAllowed
        default: .unreadable(title)
        }
    }
}

/// A file being written by callbacks, which may still come after it was closed.
private final class IncomingFile: Sendable {
    private struct State {
        var handle: FileHandle?
        var touched = ContinuousClock.now
    }

    private let state: OSAllocatedUnfairLock<State>
    private let title: String

    init(_ url: URL, title: String) throws {
        self.title = title
        let path = url.path(percentEncoded: false)
        guard FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = FileHandle(forWritingAtPath: path) else { throw Self.failure(title) }
        state = OSAllocatedUnfairLock(uncheckedState: State(handle: handle))
    }

    static func failure(_ title: String) -> CameraError {
        .card("\(title) could not be saved in Lutty's camera cache. Check the free space on this Mac.")
    }

    /// How long ago anything arrived.
    var silence: Duration { .now - state.withLockUnchecked { $0.touched } }

    func touch() { state.withLockUnchecked { $0.touched = .now } }

    func append(_ data: Data) throws {
        let isWritten = state.withLockUnchecked { state in
            state.touched = .now
            guard let handle = state.handle else { return true }
            return (try? handle.write(contentsOf: data)) != nil
        }
        if !isWritten { throw Self.failure(title) }
    }

    func close() {
        state.withLockUnchecked { state in
            try? state.handle?.close()
            state.handle = nil
        }
    }
}
