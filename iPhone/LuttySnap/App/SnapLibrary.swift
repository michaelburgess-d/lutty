import AVFoundation
import LuttyCore
import Photos
import UIKit
import UniformTypeIdentifiers

/// A photo or clip in Recent.
struct LibraryItem: Identifiable, Equatable, Sendable {
    let id: String
    let isVideo: Bool
    let date: Date
    var label: String {
        "\(isVideo ? "Clip" : "Photo"), \(date.formatted(date: .abbreviated, time: .shortened))"
    }
}

enum LibraryAccess: Sendable { case undecided, full, limited, refused }

/// Where Snap finds photos. The checks on a Mac use a folder instead of Photos.
protocol SnapLibrary: Sendable {
    func access() -> LibraryAccess
    func askForAccess() async -> LibraryAccess
    /// Newest first, without screenshots and the items in `hidden`.
    func recent(limit: Int, hiding hidden: Set<String>) async -> [LibraryItem]
    func item(_ id: String) async -> LibraryItem?
    func origin(of id: String) async -> PhotoOrigin?
    func thumbnail(_ item: LibraryItem, side: Int) async -> CGImage?
    /// A readable copy of the item as it looks in Photos now. It may come from iCloud, with progress from 0 to 1.
    func file(for item: LibraryItem, into folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL
    /// Adds a copy to Photos and returns its name there.
    func add(_ file: URL, isVideo: Bool) async throws -> String?
    /// One element for each change in Photos.
    func changes() -> AsyncStream<Void>
}

/// The phone's own Photos. It reads originals and adds copies. It never changes or deletes anything.
struct PhotosLibrary: SnapLibrary {
    func access() -> LibraryAccess { Self.access(PHPhotoLibrary.authorizationStatus(for: .readWrite)) }

    func askForAccess() async -> LibraryAccess {
        Self.access(await PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }

    private static func access(_ status: PHAuthorizationStatus) -> LibraryAccess {
        switch status {
        case .authorized: .full
        case .limited: .limited
        case .notDetermined: .undecided
        default: .refused
        }
    }

    func recent(limit: Int, hiding hidden: Set<String>) async -> [LibraryItem] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "(mediaType == %d OR mediaType == %d) AND NOT ((mediaSubtypes & %d) != 0)",
                                        PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue,
                                        PHAssetMediaSubtype.photoScreenshot.rawValue)
        options.fetchLimit = limit + hidden.count
        let found = PHAsset.fetchAssets(with: options)
        var items: [LibraryItem] = []
        found.enumerateObjects { asset, _, stop in
            if !hidden.contains(asset.localIdentifier) { items.append(Self.item(asset)) }
            if items.count == limit { stop.pointee = true }
        }
        return items
    }

    private static func item(_ asset: PHAsset) -> LibraryItem {
        LibraryItem(id: asset.localIdentifier, isVideo: asset.mediaType == .video, date: asset.creationDate ?? .distantPast)
    }

    private static func asset(_ id: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    func item(_ id: String) async -> LibraryItem? { Self.asset(id).map(Self.item) }

    func origin(of id: String) async -> PhotoOrigin? {
        guard let asset = Self.asset(id) else { return nil }
        let cloud = try? PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: [id])[id]?.get()
        return PhotoOrigin(originalFilename: PHAssetResource.assetResources(for: asset).first?.originalFilename,
                           creationDate: asset.creationDate, cloudIdentifier: cloud?.stringValue)
    }

    func thumbnail(_ item: LibraryItem, side: Int) async -> CGImage? {
        guard let asset = Self.asset(item.id) else { return nil }
        let options = PHImageRequestOptions()
        // One answer only, and nothing is downloaded for the strip.
        options.deliveryMode = .fastFormat
        options.isNetworkAccessAllowed = false
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: side, height: side),
                                                  contentMode: .aspectFill, options: options) { image, _ in
                continuation.resume(returning: image?.cgImage)
            }
        }
    }

    func file(for item: LibraryItem, into folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let asset = Self.asset(item.id) else { throw SnapProblem.gone }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = PHAssetResource.assetResources(for: asset).first?.originalFilename ?? "Photo"
        let stem = (name as NSString).deletingPathExtension
        return item.isVideo ? try await clip(asset, stem: stem, folder: folder, progress: progress)
            : try await photo(asset, stem: stem, folder: folder, progress: progress)
    }

    private func photo(_ asset: PHAsset, stem: String, folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let request = PhotosRequest()
        let options = PHImageRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.progressHandler = { value, _, _, _ in progress(value) }
        let (data, type): (Data, UTType?) = try await request.run { finish in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, type, _, info in
                if let data { finish(.success((data, type.flatMap { UTType($0) }))) } else { finish(.failure(SnapProblem.reading(info))) }
            }
        }
        let format = type?.preferredFilenameExtension?.lowercased() ?? "heic"
        let file = folder.appending(path: "\(stem).\(format == "jpeg" ? "jpg" : format)")
        if GradeEngine.isStill(file) {
            try data.write(to: file, options: .atomic)
            return file
        }
        // Apple ProRAW and other kinds Lutty doesn't read: take the picture Photos shows.
        guard let shown = UIImage(data: data), let converted = shown.heicData() else { throw SnapProblem.unreadable }
        let copy = folder.appending(path: "\(stem).heic")
        try converted.write(to: copy, options: .atomic)
        return copy
    }

    private func clip(_ asset: PHAsset, stem: String, folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let options = PHVideoRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.progressHandler = { value, _, _, _ in progress(value) }
        let found: AVAsset = try await PhotosRequest().run { finish in
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { found, _, info in
                if let found { finish(.success(found)) } else { finish(.failure(SnapProblem.reading(info))) }
            }
        }
        // An ordinary clip is a file that Snap may read where it is.
        if let direct = found as? AVURLAsset, GradeEngine.isVideo(direct.url),
           FileManager.default.isReadableFile(atPath: direct.url.path) { return direct.url }
        // Slow motion arrives as a set of instructions, so it is written out once.
        guard let export = AVAssetExportSession(asset: found, presetName: AVAssetExportPresetHEVCHighestQuality) else {
            throw SnapProblem.unreadable
        }
        let file = folder.appending(path: "\(stem).mov")
        try await export.export(to: file, as: .mov)
        return file
    }

    func add(_ file: URL, isVideo: Bool) async throws -> String? {
        let added = AddedName()
        try await PHPhotoLibrary.shared().performChanges {
            let request = isVideo ? PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: file)
                : PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: file)
            added.name = request?.placeholderForCreatedAsset?.localIdentifier
        }
        return added.name
    }

    /// Photos fills it in before `performChanges` returns.
    private final class AddedName: @unchecked Sendable { var name: String? }

    func changes() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let observer = Observer { continuation.yield() }
            PHPhotoLibrary.shared().register(observer)
            continuation.onTermination = { _ in PHPhotoLibrary.shared().unregisterChangeObserver(observer) }
        }
    }

    private final class Observer: NSObject, PHPhotoLibraryChangeObserver, Sendable {
        private let onChange: @Sendable () -> Void
        init(_ onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }
        func photoLibraryDidChange(_ change: PHChange) { onChange() }
    }
}

/// One request to Photos that stops when its task is cancelled and answers exactly once.
private final class PhotosRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var number: PHImageRequestID?
    private var isCancelled = false
    private var isFinished = false

    func run<Value>(_ start: (@escaping (Result<Value, any Error>) -> Void) -> PHImageRequestID) async throws -> Value {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, any Error>) in
                let number = start { result in
                    let isFirst = self.lock.withLock {
                        defer { self.isFinished = true }
                        return !self.isFinished
                    }
                    guard isFirst else { return }
                    nonisolated(unsafe) let result = result
                    continuation.resume(with: result)
                }
                let stop = lock.withLock {
                    self.number = number
                    return isCancelled
                }
                if stop { PHImageManager.default().cancelImageRequest(number) }
            }
        } onCancel: {
            let number = lock.withLock {
                isCancelled = true
                return self.number
            }
            if let number { PHImageManager.default().cancelImageRequest(number) }
        }
    }
}

enum SnapProblem: LocalizedError {
    case gone, unreadable, offline, photos(String)

    static func reading(_ info: [AnyHashable: Any]?) -> any Error {
        if info?[PHImageCancelledKey] as? Bool == true { return CancellationError() }
        if info?[PHImageResultIsInCloudKey] as? Bool == true { return SnapProblem.offline }
        return (info?[PHImageErrorKey] as? any Error).map { SnapProblem.photos($0.localizedDescription) } ?? SnapProblem.unreadable
    }

    var errorDescription: String? {
        switch self {
        case .gone: "This item is no longer in Photos."
        case .unreadable: "Snap can't read this item. Try it again in a moment, in case the phone is still processing it."
        case .offline: "This item is in iCloud. Connect to the internet and try again."
        case let .photos(reason): "Photos couldn't open this item. \(reason)"
        }
    }
}
