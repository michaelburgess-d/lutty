#if os(macOS)
import CoreServices
import Foundation
import LuttyFoundation

/// Typed subset of Spotlight (`MDItem`) attributes mapped into provisional `MediaMetadata`.
public struct SpotlightAttributes: Sendable, Equatable {
    public var contentCreationDate: Date?
    public var durationSeconds: Double?
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    /// `kMDItemOrientation`: `0` = Landscape, `1` = Portrait.
    public var orientation: Int?
    public var fileSize: Int64?
    public var latitude: Double?
    public var longitude: Double?
    public var acquisitionMake: String?
    public var acquisitionModel: String?
    public var fileCreationDate: Date?

    public init(
        contentCreationDate: Date? = nil,
        durationSeconds: Double? = nil,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        orientation: Int? = nil,
        fileSize: Int64? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        acquisitionMake: String? = nil,
        acquisitionModel: String? = nil,
        fileCreationDate: Date? = nil
    ) {
        self.contentCreationDate = contentCreationDate
        self.durationSeconds = durationSeconds
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.orientation = orientation
        self.fileSize = fileSize
        self.latitude = latitude
        self.longitude = longitude
        self.acquisitionMake = acquisitionMake
        self.acquisitionModel = acquisitionModel
        self.fileCreationDate = fileCreationDate
    }
}

/// Abstracts Spotlight lookup so tests can verify provisional mapping, fallback, and unavailability deterministically.
public protocol SpotlightAttributeProvider: Sendable {
    func attributes(for files: [URL], in folder: URL?, timeout: Duration) async -> [URL: SpotlightAttributes]
}

/// Live Spotlight provider backed by CoreServices `MDQuery` (single-folder batch) and `MDItemCreateWithURL` fallback.
public struct CoreServicesSpotlightProvider: SpotlightAttributeProvider {
    private static let spotlightQueue = DispatchQueue(
        label: "com.lutty.spotlight-metadata",
        qos: .utility,
        attributes: .concurrent
    )

    private final class QueryCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var activeQuery: MDQuery?

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func register(_ query: MDQuery) -> Bool {
            lock.lock()
            if cancelled {
                lock.unlock()
                MDQueryStop(query)
                return false
            }
            activeQuery = query
            lock.unlock()
            return true
        }

        func clearQuery() {
            lock.lock()
            activeQuery = nil
            lock.unlock()
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let query = activeQuery
            activeQuery = nil
            lock.unlock()
            if let query {
                MDQueryStop(query)
            }
        }
    }

    public init() {}

    public func attributes(for files: [URL], in folder: URL?, timeout: Duration) async -> [URL: SpotlightAttributes] {
        guard !files.isEmpty, !Task.isCancelled else { return [:] }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        guard clock.now < deadline else { return [:] }

        let cancellation = QueryCancellation()
        let (stream, continuation) = AsyncStream<[URL: SpotlightAttributes]>.makeStream(bufferingPolicy: .bufferingOldest(1))

        Self.spotlightQueue.async {
            defer { continuation.finish() }
            let result = Self.readSynchronously(
                files: files,
                in: folder,
                deadline: deadline,
                cancellation: cancellation
            )
            if !cancellation.isCancelled {
                continuation.yield(result)
            }
        }

        let timer = Task {
            try? await clock.sleep(until: deadline)
            cancellation.cancel()
            continuation.finish()
        }
        defer {
            cancellation.cancel()
            timer.cancel()
            continuation.finish()
        }
        let found = await withTaskCancellationHandler {
            var iterator = stream.makeAsyncIterator()
            return await iterator.next()
        } onCancel: {
            cancellation.cancel()
            timer.cancel()
            continuation.finish()
        }
        return found ?? [:]
    }

    private static var requestedKeys: [CFString] {
        [
            kMDItemContentCreationDate,
            kMDItemDurationSeconds,
            kMDItemPixelWidth,
            kMDItemPixelHeight,
            kMDItemOrientation,
            kMDItemFSSize,
            kMDItemLatitude,
            kMDItemLongitude,
            kMDItemAcquisitionMake,
            kMDItemAcquisitionModel,
        ]
    }

    private static func readSynchronously(
        files: [URL],
        in folder: URL?,
        deadline: ContinuousClock.Instant,
        cancellation: QueryCancellation
    ) -> [URL: SpotlightAttributes] {
        let localFiles = files.filter(\.isFileURL)
        guard !localFiles.isEmpty, !cancellation.isCancelled else { return [:] }

        if let folder, folder.isFileURL {
            let resolvedFolder = folder.resolvingSymlinksInPath().standardizedFileURL
            if allDirectChildren(of: resolvedFolder, files: localFiles) {
                let batched = queryFolder(
                    resolvedFolder,
                    files: localFiles,
                    deadline: deadline,
                    cancellation: cancellation
                )
                if !batched.isEmpty || cancellation.isCancelled || ContinuousClock.now >= deadline {
                    return batched
                }
            }
        }

        return readPerFile(localFiles, deadline: deadline, cancellation: cancellation)
    }

    private static func allDirectChildren(of resolvedFolder: URL, files: [URL]) -> Bool {
        let folderPath = resolvedFolder.path
        return files.allSatisfy {
            $0.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path == folderPath
        }
    }

    private static func queryFolder(
        _ resolvedFolder: URL,
        files: [URL],
        deadline: ContinuousClock.Instant,
        cancellation: QueryCancellation
    ) -> [URL: SpotlightAttributes] {
        guard !cancellation.isCancelled, ContinuousClock.now < deadline else { return [:] }
        let resolvedFolderPath = resolvedFolder.path

        var urlByPath: [String: URL] = [:]
        urlByPath.reserveCapacity(files.count * 2)
        for file in files {
            urlByPath[file.standardizedFileURL.path] = file
            urlByPath[file.resolvingSymlinksInPath().standardizedFileURL.path] = file
        }

        // Restrict to audiovisual and still-image content types so non-media files in subfolders
        // cannot exhaust the query result cap.
        let predicate = "(kMDItemContentTypeTree == 'public.audiovisual-content' || kMDItemContentTypeTree == 'public.image')" as CFString
        guard let query = MDQueryCreate(kCFAllocatorDefault, predicate, nil, nil) else {
            return [:]
        }
        let scopePaths = [resolvedFolderPath as CFString] as CFArray
        MDQuerySetSearchScope(query, scopePaths, 0)
        MDQuerySetMaxCount(query, max(files.count * 2, 10_000))
        guard cancellation.register(query) else { return [:] }
        defer {
            cancellation.clearQuery()
            MDQueryStop(query)
        }
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else {
            return [:]
        }

        let count = MDQueryGetResultCount(query)
        guard count > 0 else { return [:] }

        var results: [URL: SpotlightAttributes] = [:]
        results.reserveCapacity(min(count, files.count))
        for index in 0..<count {
            if cancellation.isCancelled || ContinuousClock.now >= deadline { break }
            guard let rawPtr = MDQueryGetResultAtIndex(query, index) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(rawPtr).takeUnretainedValue()
            guard let itemPath = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
            let resolvedItem = URL(fileURLWithPath: itemPath).resolvingSymlinksInPath().standardizedFileURL
            guard resolvedItem.deletingLastPathComponent().path == resolvedFolderPath else { continue }
            let standardized = URL(fileURLWithPath: itemPath).standardizedFileURL.path
            guard let url = urlByPath[itemPath] ?? urlByPath[standardized] ?? urlByPath[resolvedItem.path] else { continue }
            if let attrs = extractAttributes(from: item, fileURL: url) {
                results[url] = attrs
            }
        }
        return results
    }

    private static func readPerFile(
        _ files: [URL],
        deadline: ContinuousClock.Instant,
        cancellation: QueryCancellation
    ) -> [URL: SpotlightAttributes] {
        var results: [URL: SpotlightAttributes] = [:]
        results.reserveCapacity(files.count)
        for url in files {
            if cancellation.isCancelled || ContinuousClock.now >= deadline { break }
            guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url.mediaFile as CFURL) else { continue }
            if let attrs = extractAttributes(from: item, fileURL: url) {
                results[url] = attrs
            }
        }
        return results
    }

    private static func extractAttributes(from item: MDItem, fileURL: URL) -> SpotlightAttributes? {
        guard let rawDict = MDItemCopyAttributes(item, requestedKeys as CFArray) as? [String: Any],
              !rawDict.isEmpty else { return nil }

        let creationDate = try? fileURL.mediaFile.resourceValues(forKeys: [.creationDateKey]).creationDate
        return SpotlightAttributes(
            contentCreationDate: rawDict[kMDItemContentCreationDate as String] as? Date,
            durationSeconds: doubleValue(rawDict[kMDItemDurationSeconds as String]),
            pixelWidth: intValue(rawDict[kMDItemPixelWidth as String]),
            pixelHeight: intValue(rawDict[kMDItemPixelHeight as String]),
            orientation: intValue(rawDict[kMDItemOrientation as String]),
            fileSize: int64Value(rawDict[kMDItemFSSize as String]),
            latitude: doubleValue(rawDict[kMDItemLatitude as String]),
            longitude: doubleValue(rawDict[kMDItemLongitude as String]),
            acquisitionMake: rawDict[kMDItemAcquisitionMake as String] as? String,
            acquisitionModel: rawDict[kMDItemAcquisitionModel as String] as? String,
            fileCreationDate: creationDate
        )
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    private static func intValue(_ value: Any?) -> Int? {
        guard let number = doubleValue(value), number >= Double(Int.min), number <= Double(Int.max) else { return nil }
        return Int(number.rounded())
    }

    private static func int64Value(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.int64Value
    }
}

/// Reads provisional folder metadata from Spotlight (`MDQuery` / `MDItem`) for instant initial sort/group/badges
/// before native `MediaMetadataReader` confirms each file in the background (Plan 53 + Plan 94).
public enum SpotlightMetadataReader {
    /// Reads provisional metadata for `files`. Returns only URLs where Spotlight yielded at least one usable
    /// attribute, and returns `[:]` cleanly when Spotlight is unavailable, unindexed, cancelled, or timed out.
    public static func readProvisional(
        _ files: [URL],
        in folder: URL? = nil,
        timeout: Duration = .milliseconds(1500),
        provider: any SpotlightAttributeProvider = CoreServicesSpotlightProvider()
    ) async -> [URL: MediaMetadata] {
        guard !files.isEmpty, !Task.isCancelled else { return [:] }
        let raw = await provider.attributes(for: files, in: folder, timeout: timeout)
        guard !Task.isCancelled, !raw.isEmpty else { return [:] }
        var result: [URL: MediaMetadata] = [:]
        result.reserveCapacity(raw.count)
        for (url, attrs) in raw {
            if let mapped = metadata(from: attrs) {
                result[url] = mapped
            }
        }
        return result
    }

    /// Maps typed Spotlight attributes into provisional `MediaMetadata`.
    /// Never sets `transfer`, `audioTracks`, or `utcOffsetSeconds` (Spotlight does not preserve capture time zones).
    package static func metadata(from attrs: SpotlightAttributes) -> MediaMetadata? {
        var meta = MediaMetadata()
        var hasUsableAttribute = false

        if let date = attrs.contentCreationDate, date.timeIntervalSinceReferenceDate.isFinite {
            meta.captureDate = date
            meta.utcOffsetSeconds = nil
            meta.captureTimeAssumesLocalZone = true
            hasUsableAttribute = true
        }

        if let duration = attrs.durationSeconds, duration.isFinite, duration >= 0 {
            meta.duration = duration
            hasUsableAttribute = true
        }

        if let rawWidth = attrs.pixelWidth, let rawHeight = attrs.pixelHeight, rawWidth > 0, rawHeight > 0 {
            let size: MediaMetadata.PixelSize
            switch attrs.orientation {
            case 1 where rawWidth > rawHeight:
                // kMDItemOrientation == 1 means Portrait.
                size = MediaMetadata.PixelSize(width: rawHeight, height: rawWidth)
            case 0 where rawHeight > rawWidth:
                // kMDItemOrientation == 0 means Landscape.
                size = MediaMetadata.PixelSize(width: rawHeight, height: rawWidth)
            default:
                size = MediaMetadata.PixelSize(width: rawWidth, height: rawHeight)
            }
            meta.pixelSize = size
            hasUsableAttribute = true
        }

        if let size = attrs.fileSize, size >= 0 {
            meta.fileSize = size
            hasUsableAttribute = true
        }

        if let lat = attrs.latitude, let lon = attrs.longitude,
           lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon) {
            meta.latitude = lat
            meta.longitude = lon
            hasUsableAttribute = true
        }

        if let make = trimmedNonEmpty(attrs.acquisitionMake) {
            meta.make = make
            hasUsableAttribute = true
        }

        if let model = trimmedNonEmpty(attrs.acquisitionModel) {
            meta.model = model
            hasUsableAttribute = true
        }

        guard hasUsableAttribute else { return nil }

        if let fileCreated = attrs.fileCreationDate, fileCreated.timeIntervalSinceReferenceDate.isFinite {
            meta.fileCreationDate = fileCreated
        }

        // Explicitly guarantee provisional Spotlight entries never claim transfer or audioTracks.
        meta.transfer = nil
        meta.audioTracks = nil
        return meta
    }

    private static func trimmedNonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
#endif
