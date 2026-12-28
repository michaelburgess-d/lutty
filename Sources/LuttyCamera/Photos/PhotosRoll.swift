import AppKit
@preconcurrency import AVFoundation
import Foundation
import LuttyFoundation
import os
import Photos
import UniformTypeIdentifiers

/// The newest photos and clips in Apple Photos, each as it looks there now. It only ever reads.
///
/// An edited photo is its edited version and a Live Photo keeps its motion with the still. Screenshots, screen recordings and hidden items
/// are left out. What is only in iCloud shows its small picture, and is downloaded once its file is asked for.
public final class PhotosRoll: CameraRoll {
    /// One downloadable file belonging to an item (a RAW+JPEG pair has two).
    private struct Entry: @unchecked Sendable {
        var resource: PHAssetResource
        var fileName: String
        var isRAW: Bool
        var isSonyRaw: Bool
    }

    private struct Found: @unchecked Sendable {
        var asset: PHAsset
        var entries: [Entry]
        var title: String
        /// Changes when the photo is edited, so an older copy is never taken for it.
        var key: String
        var created: Date?
        /// True when a clip has adjustments or slow-motion without a materialized `.fullSizeVideo`.
        var needsVideoExport: Bool
    }

    private struct ExportBox: @unchecked Sendable {
        let session: AVAssetExportSession
    }

    private struct Picture: @unchecked Sendable {
        var image: CGImage
        /// False for the small stand-in that is on this Mac while the rest is in iCloud.
        var isFinal: Bool
    }

    private static let firstBatch = 40

    private let limit: Int
    private let kind: RollItem.Kind?
    private let since: CameraClock?
    private let sinceDate: Date?
    private let cache: RollFileCache
    /// The local identifier of each item.
    private let index = OSAllocatedUnfairLock(initialState: RollIndex<String>())
    private let gate = PreviewGate(slots: 6)
    private let previews = PreviewMemory()

    /// `PhotosAccess` must be allowed before `items()` is read. It never asks by itself.
    public init(limit: Int = 500, kind: RollItem.Kind? = nil, since: CameraClock? = nil, sinceDate: Date? = nil, cache: RollFileCache = .standard) {
        self.limit = limit
        self.kind = kind
        self.since = since
        self.sinceDate = sinceDate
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
        guard PhotosAccess.current().canRead else { return continuation.finish(throwing: PhotosError.notAllowed) }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        // Neither shared albums nor what came from iTunes.
        options.includeAssetSourceTypes = .typeUserLibrary
        options.wantsIncrementalChangeDetails = false
        var predicates: [NSPredicate] = []
        if kind == nil {
            predicates.append(NSPredicate(format: "mediaType == %d OR mediaType == %d",
                                          PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue))
        }
        if let sinceDate {
            predicates.append(NSPredicate(format: "creationDate >= %@", sinceDate as NSDate))
        }
        if let since {
            // Leave a 1-day margin in the SQLite query for DST / zone boundaries; exact check follows in Swift.
            let approxSeconds = Double(since.milliseconds) / 1000 - Double(TimeZone.current.secondsFromGMT()) - 86_400
            let floorDate = Date(timeIntervalSince1970: max(0, approxSeconds))
            predicates.append(NSPredicate(format: "creationDate >= %@", floorDate as NSDate))
        }
        if !predicates.isEmpty {
            options.predicate = predicates.count == 1 ? predicates[0] : NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        }
        let assets: PHFetchResult<PHAsset> = switch kind {
        case .photo: PHAsset.fetchAssets(with: .image, options: options)
        case .clip: PHAsset.fetchAssets(with: .video, options: options)
        case nil: PHAsset.fetchAssets(with: options)
        }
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
                if let sinceDate, (asset.creationDate ?? asset.modificationDate ?? .distantPast) < sinceDate { return }
                if let since, let created = asset.creationDate, CameraClock(photoDate: created) < since { return }
                guard let item = Self.item(asset) else { return }
                if let since, item.taken < since { return }
                batch.append((item, asset.localIdentifier))
                count += 1
            }
            place += 1
            if batch.count >= size {
                publish()
                if size < Int.max / 4 { size *= 4 }
            }
        }
        if !isStopped(), (!batch.isEmpty || found.items.isEmpty) { publish() }
        continuation.finish()
    }

    /// Nil for what Lutty leaves out.
    private static func item(_ asset: PHAsset) -> RollItem? {
        let isClip = asset.mediaType == .video
        guard isClip || asset.mediaType == .image, asset.mediaSubtypes.isDisjoint(with: [.photoScreenshot, .videoScreenRecording]) else { return nil }
        let resources = PHAssetResource.assetResources(for: asset)
        let chosen = mediaResources(resources, isClip: isClip)
        guard !chosen.isEmpty else { return nil }
        let name = title(resources, chosen: chosen, isClip: isClip) ?? "Photo"
        let createdDate = asset.creationDate ?? asset.modificationDate
        let taken = CameraClock(photoDate: createdDate ?? .distantPast)
        let hasRAW = !isClip && chosen.contains(where: isRAW)
        let hasJPEG = !isClip && chosen.contains { !isRAW($0) }
        let canOpen = isClip || hasJPEG || chosen.contains(where: isSonyRaw)
        var item = RollItem(id: RollItem.id(name: name, taken: taken), name: name, kind: isClip ? .clip : .photo, taken: taken,
                        hasRAW: hasRAW, hasJPEG: hasJPEG, canOpen: canOpen, createdAt: createdDate)
        item.hasMotion = motion(asset, resources) != nil
        return item
    }

    private static func motion(_ asset: PHAsset, _ resources: [PHAssetResource]) -> PHAssetResource? {
        guard asset.mediaSubtypes.contains(.photoLive) else { return nil }
        return resources.first { $0.type == .fullSizePairedVideo } ?? resources.first { $0.type == .pairedVideo }
    }

    private static func isRAW(_ resource: PHAssetResource) -> Bool {
        UTType(resource.uniformTypeIdentifier)?.conforms(to: .rawImage) == true
    }

    private static func isSonyRaw(_ resource: PHAssetResource) -> Bool {
        let suffix = (resource.originalFilename as NSString).pathExtension.lowercased()
        return suffix == "arw" || resource.uniformTypeIdentifier == "com.sony.arw-raw-image"
    }

    /// The current file(s) of the asset: the edited render when edited, else all photo/RAW resources (or the video).
    /// Never the short clip of a Live Photo.
    private static func mediaResources(_ resources: [PHAssetResource], isClip: Bool) -> [PHAssetResource] {
        if isClip {
            if let full = resources.first(where: { $0.type == .fullSizeVideo }) { return [full] }
            if let video = resources.first(where: { $0.type == .video }) { return [video] }
            return []
        }
        if let full = resources.first(where: { $0.type == .fullSizePhoto }) { return [full] }
        let photos = resources.filter { $0.type == .photo || $0.type == .alternatePhoto }
        return photos.filter { !isRAW($0) } + photos.filter { isRAW($0) }
    }

    /// True when copying the raw `.video` file would lose slow-motion or non-destructive edits.
    private static func needsVideoExport(_ asset: PHAsset, resources: [PHAssetResource]) -> Bool {
        guard asset.mediaType == .video else { return false }
        // If Photos already materialized the edited full-size video, copying it directly keeps edits and HDR verbatim.
        if resources.contains(where: { $0.type == .fullSizeVideo }) { return false }
        return asset.hasAdjustments
            || resources.contains(where: { $0.type == .adjustmentData })
            || asset.mediaSubtypes.contains(.videoHighFrameRate)
    }

    /// The name the camera gave it. Photos calls every edited file "FullSizeRender".
    private static func title(_ resources: [PHAssetResource], chosen: [PHAssetResource], isClip: Bool) -> String? {
        let original = resources.first { $0.type == (isClip ? .video : .photo) }
            ?? resources.first { $0.type == .alternatePhoto }
            ?? chosen.first
        let stem = original.map { ($0.originalFilename as NSString).deletingPathExtension } ?? ""
        let safe = PhotoSources.cleanStem(stem)
        return safe.isEmpty ? nil : safe
    }

    private static func choose(_ which: RollFile, from entries: [Entry]) -> [Entry] {
        let stills = entries.filter { $0.resource.type != .pairedVideo && $0.resource.type != .fullSizePairedVideo }
        switch which {
        case .quick:
            return (stills.first { !$0.isRAW } ?? stills.first).map { [$0] } ?? []
        case .best:
            // Prefer Sony ARW when present, else rendered/HEIC/JPEG, else any remaining entry.
            return (stills.first { $0.isSonyRaw } ?? stills.first { !$0.isRAW } ?? stills.first).map { [$0] } ?? []
        case .all:
            return entries
        }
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
            let resources = PHAssetResource.assetResources(for: asset)
            let chosen = Self.mediaResources(resources, isClip: isClip)
            guard !chosen.isEmpty else { throw PhotosError.unreadable(item.name) }
            let exportClip = Self.needsVideoExport(asset, resources: resources)
            var entries: [Entry] = chosen.map { resource in
                let raw = !isClip && Self.isRAW(resource)
                let sonyRaw = raw && Self.isSonyRaw(resource)
                let known = (resource.originalFilename as NSString).pathExtension
                let suffix: String
                if exportClip {
                    suffix = "mov"
                } else if !known.isEmpty {
                    suffix = known
                } else {
                    suffix = UTType(resource.uniformTypeIdentifier)?.preferredFilenameExtension ?? (isClip ? "mov" : "jpg")
                }
                return Entry(resource: resource, fileName: "\(item.name).\(suffix)", isRAW: raw, isSonyRaw: sonyRaw)
            }
            if let movie = Self.motion(asset, resources) {
                entries.append(Entry(resource: movie, fileName: "\(item.name).MOV", isRAW: false, isSonyRaw: false))
            }
            let version = Int((asset.modificationDate ?? .distantPast).timeIntervalSince1970 * 1000)
            return Found(asset: asset, entries: entries, title: item.name, key: "\(asset.localIdentifier)-\(version)",
                         created: asset.creationDate, needsVideoExport: exportClip)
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
        guard let found = try? await find(item) else { return false }
        for entry in found.entries {
            if cache.existing(found.key, name: entry.fileName, size: nil) != nil { continue }
            // Photos has no question for this. It either starts to hand the file over, or says that it needs the network.
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = false
            let gate = CancellableContinuationGate<Bool>()
            let request = PHAssetResourceManager.default().requestData(for: entry.resource, options: options) { _ in
                gate.resolve(.success(false))
            } completionHandler: { error in
                gate.resolve(.success(error != nil))
            }
            let answer = try? await gate.wait(within: .seconds(5), or: PhotosError.unreadable(item.name))
            PHAssetResourceManager.default().cancelDataRequest(request)
            if answer ?? true { return true }
        }
        return false
    }

    public func files(_ item: RollItem, _ which: RollFile, progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        try await fetchAll(try await find(item), which, progress: progress)
    }

    public func copy(_ item: RollItem, _ which: RollFile, into folder: URL,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        let found = try await find(item)
        let urls = try await fetchAll(found, which, progress: progress)
        var copies: [URL] = []
        for cached in urls {
            copies.append(try await VerifiedCopy.keep(cached, modified: found.created, into: folder))
        }
        return copies
    }

    private func fetchAll(_ found: Found, _ which: RollFile, progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        let entries = Self.choose(which, from: found.entries)
        guard !entries.isEmpty else { throw PhotosError.unreadable(found.title) }
        var urls: [URL] = []
        let count = Double(entries.count)
        for (offset, entry) in entries.enumerated() {
            let base = Double(offset)
            urls.append(try await fetch(found, entry: entry) { part in
                progress((base + part) / count)
            })
        }
        progress(1)
        return urls
    }

    private func fetch(_ found: Found, entry: Entry, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let url = try await cache.file(found.key, name: entry.fileName, size: nil) { folder in
            let url = folder.appending(path: entry.fileName)
            if found.needsVideoExport {
                try await Self.exportClip(found, to: url, progress: progress)
            } else {
                try await Self.download(entry.resource, title: found.title, to: url, progress: progress)
            }
            return url
        }
        progress(1)
        return url
    }

    /// Writes the file as Photos hands it over, from this Mac or from iCloud, and gives it its name once it is complete.
    private static func download(_ resource: PHAssetResource, title: String, to url: URL,
                                 progress: @escaping @Sendable (Double) -> Void) async throws {
        let unfinished = url.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).lutty-part")
        let file = try PhotoDownload(unfinished, title: title)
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
        let request = PHAssetResourceManager.default().requestData(for: resource, options: options) { data in
            do { try file.append(data) } catch { gate.resolve(.failure(error)) }
        } completionHandler: { error in
            if let error { gate.resolve(.failure(failure(error, title))) } else { gate.resolve(.success(())) }
        }
        // A large clip may take many minutes, so only silence has a limit.
        let watch = Task {
            while file.silence < .seconds(60) { try await Task.sleep(for: .seconds(1)) }
            gate.resolve(.failure(PhotosError.offline(title)))
        }
        defer { watch.cancel() }
        do {
            try await withTaskCancellationHandler { try await gate.wait() } onCancel: { gate.cancel() }
        } catch {
            PHAssetResourceManager.default().cancelDataRequest(request)
            throw error
        }
        try file.finish()
        do { try FileManager.default.moveItem(at: unfinished, to: url) } catch { throw PhotoDownload.failure(title) }
    }

    /// Exports the current version of an adjusted or slow-motion clip via `PHImageManager`, using HEVC Highest Quality
    /// in QuickTime `.mov` so edits and slow-motion ramps are baked in without falling back to an 8-bit H.264 SDR preset.
    private static func exportClip(_ found: Found, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let title = found.title
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let downloaded = OSAllocatedUnfairLock(initialState: false)
        let lastActivity = OSAllocatedUnfairLock(initialState: ContinuousClock.now)

        let options = PHVideoRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.progressHandler = { part, _, stop, _ in
            lastActivity.withLock { $0 = .now }
            if cancelled.withLock({ $0 }) {
                stop.pointee = true
                return
            }
            downloaded.withLock { $0 = true }
            progress(min(0.5, max(0, part * 0.5)))
        }

        let sessionGate = CancellableContinuationGate<ExportBox>()
        let request = PHImageManager.default().requestExportSession(
            forVideo: found.asset,
            options: options,
            exportPreset: AVAssetExportPresetHEVCHighestQuality
        ) { session, info in
            if let error = info?[PHImageErrorKey] as? NSError {
                sessionGate.resolve(.failure(failure(error, title)))
            } else if info?[PHImageCancelledKey] as? Bool == true {
                sessionGate.cancel()
            } else if let session {
                sessionGate.resolve(.success(ExportBox(session: session)))
            } else {
                sessionGate.resolve(.failure(PhotosError.unreadable(title)))
            }
        }

        let watch = Task {
            while ContinuousClock.now - lastActivity.withLock({ $0 }) < .seconds(60) {
                try await Task.sleep(for: .seconds(1))
            }
            sessionGate.resolve(.failure(PhotosError.offline(title)))
        }
        let box: ExportBox
        do {
            box = try await withTaskCancellationHandler {
                try await sessionGate.wait()
            } onCancel: {
                cancelled.withLock { $0 = true }
                PHImageManager.default().cancelImageRequest(request)
                sessionGate.cancel()
            }
            watch.cancel()
        } catch {
            watch.cancel()
            cancelled.withLock { $0 = true }
            PHImageManager.default().cancelImageRequest(request)
            throw error
        }

        let session = box.session
        guard let fileType = [AVFileType.mov, .mp4].first(where: { session.supportedFileTypes.contains($0) })
            ?? session.supportedFileTypes.first else {
            throw PhotosError.unreadable(title)
        }
        let tempExt = UTType(fileType.rawValue)?.preferredFilenameExtension ?? (fileType == .mp4 ? "mp4" : "mov")
        let unfinished = url.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).lutty-part.\(tempExt)")
        try? FileManager.default.removeItem(at: unfinished)
        defer { try? FileManager.default.removeItem(at: unfinished) }

        session.outputURL = unfinished
        session.outputFileType = fileType

        let didDownload = downloaded.withLock { $0 }
        let exportGate = CancellableContinuationGate<Void>()
        let ticker = Task {
            while !Task.isCancelled {
                try await Task.sleep(for: .milliseconds(100))
                let part = Double(box.session.progress)
                if part > 0 { progress(didDownload ? 0.5 + part * 0.5 : part) }
            }
        }
        defer { ticker.cancel() }

        session.exportAsynchronously {
            switch box.session.status {
            case .completed:
                if !exportGate.resolve(.success(())) {
                    try? FileManager.default.removeItem(at: unfinished)
                }
            case .cancelled:
                try? FileManager.default.removeItem(at: unfinished)
                exportGate.cancel()
            default:
                try? FileManager.default.removeItem(at: unfinished)
                let error = box.session.error.map { failure($0, title) } ?? PhotosError.unreadable(title)
                exportGate.resolve(.failure(error))
            }
        }

        do {
            try await withTaskCancellationHandler {
                try await exportGate.wait()
            } onCancel: {
                box.session.cancelExport()
                exportGate.cancel()
            }
        } catch {
            box.session.cancelExport()
            throw error
        }

        try Task.checkCancellation()
        var info = stat()
        guard lstat(unfinished.path(percentEncoded: false), &info) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else {
            throw PhotosError.unreadable(title)
        }
        try Task.checkCancellation()
        do { try FileManager.default.moveItem(at: unfinished, to: url) } catch { throw PhotoDownload.failure(title) }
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
private final class PhotoDownload: Sendable {
    private struct State {
        var handle: FileHandle?
        var bytesWritten: UInt64 = 0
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
            guard (try? handle.write(contentsOf: data)) != nil else { return false }
            state.bytesWritten += UInt64(data.count)
            return true
        }
        if !isWritten { throw Self.failure(title) }
    }

    /// Flushes and closes the file, failing if the write failed or Photos delivered zero bytes.
    func finish() throws {
        let (handle, bytes) = state.withLockUnchecked { state -> (FileHandle?, UInt64) in
            defer { state.handle = nil }
            return (state.handle, state.bytesWritten)
        }
        if let handle {
            do {
                try handle.synchronize()
                try handle.close()
            } catch {
                throw Self.failure(title)
            }
        }
        guard bytes > 0 else { throw PhotosError.unreadable(title) }
    }

    func close() {
        state.withLockUnchecked { state in
            try? state.handle?.close()
            state.handle = nil
        }
    }
}
