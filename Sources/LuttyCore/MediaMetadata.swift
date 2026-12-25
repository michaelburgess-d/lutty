import AVFoundation
import CoreMedia
import Foundation
import LuttyFoundation
import ImageIO
import os

public struct MediaMetadata: Codable, Sendable, Equatable {
    public struct PixelSize: Codable, Sendable, Equatable {
        public let width: Int
        public let height: Int
    }

    public enum Orientation: String, Codable, Sendable {
        case landscape, portrait, square
    }

    public enum Flag: String, Codable, Sendable {
        case tooShort = "too-short"
    }

    public struct AudioTrack: Codable, Sendable, Equatable {
        public let id: Int32
        public let channels: Int?
        /// Core Audio channel labels in track order, when a valid layout is available.
        public let channelLabels: [UInt32]?
    }

    public internal(set) var captureDate: Date?
    /// Offset from UTC stored by the source. Zone-less capture times use the Mac's current zone.
    public internal(set) var utcOffsetSeconds: Int?
    public internal(set) var captureTimeAssumesLocalZone: Bool?
    /// Filesystem date for undated media, independent of the embedded capture date.
    public internal(set) var fileCreationDate: Date?
    public internal(set) var latitude: Double?
    public internal(set) var longitude: Double?
    /// Display dimensions after the image orientation or video track transform.
    public internal(set) var pixelSize: PixelSize?
    public internal(set) var duration: Double?
    public internal(set) var frameRate: Double?
    public internal(set) var transfer: VideoTransfer?
    /// Nil when unavailable or inapplicable. An empty array means a video has no audio tracks.
    public internal(set) var audioTracks: [AudioTrack]?
    public internal(set) var make: String?
    public internal(set) var model: String?
    public internal(set) var lens: String?
    /// Exposure settings; for a video, those of its first frame.
    public internal(set) var iso: Double?
    public internal(set) var shutterSeconds: Double?
    public internal(set) var aperture: Double?
    /// The lens's own focal length in millimetres, not the 35 mm equivalent.
    public internal(set) var focalLength: Double?
    /// The curve and gamut a Sony video was recorded with, such as `S-Log3 / S-Gamut3.Cine`.
    public internal(set) var pictureProfile: String?
    /// Electronic image stabilisation already applied by the camera or drone (`EIS:RS` / `EIS:HS`).
    public internal(set) var cameraStabilisation: CameraStabilisation?
    /// True for a DJI clip whose data track can hold where it was flown, and holds the drone's serial number.
    public internal(set) var hasDroneData: Bool?
    public internal(set) var fileSize: Int64?

    /// A subsecond clip is flagged for review without changing its mark.
    public var flags: [Flag] {
        guard let duration, duration.isFinite, duration > 0, duration < 1 else { return [] }
        return [.tooShort]
    }

    public var orientation: Orientation? {
        guard let pixelSize else { return nil }
        if pixelSize.width == pixelSize.height { return .square }
        return pixelSize.width > pixelSize.height ? .landscape : .portrait
    }
}

public enum MediaMetadataReader {
    /// Reads properties of a local file without decoding its pixels or audio. Missing tags and unsupported
    /// media properties are nil. A timeout bounds the caller's wait even during a synchronous ImageIO read.
    public static func read(_ source: URL, timeout: Duration = .seconds(5)) async throws -> MediaMetadata {
        try await withinDeadline(timeout) { _ in await readFile(source) }
    }

    package static func readWithFormat(_ source: URL) async throws -> (MediaMetadata, MediaFormats.Probe) {
        try await withinDeadline(.seconds(15)) { _ in
            async let metadata = readFile(source)
            async let format = MediaFormats.probe(source)
            return try await (metadata, format)
        }
    }

    private struct CatalogCacheEntry: Codable {
        let timeZone: String
        let metadata: MediaMetadata
    }

    private actor CatalogCacheWriter {
        private struct Entry {
            let file: URL
            let source: SourceFingerprint
            let key: AnalysisCacheKey
            let metadata: MediaMetadata
        }

        private let cache: AnalysisCache
        private let generation: String
        private let zone: String
        private let deadline: ContinuousClock.Instant
        // Outside the actor, so readers never wait for a database write.
        private let pending = OSAllocatedUnfairLock(initialState: [Entry]())

        init(cache: AnalysisCache, generation: String, zone: String, deadline: ContinuousClock.Instant) {
            self.cache = cache
            self.generation = generation
            self.zone = zone
            self.deadline = deadline
        }

        nonisolated func append(_ metadata: MediaMetadata, for file: URL,
                                lookup: (source: SourceFingerprint, key: AnalysisCacheKey)) {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return }
            let entry = Entry(file: file, source: lookup.source, key: lookup.key, metadata: metadata)
            pending.withLock { $0.append(entry) }
        }

        func flushPeriodically() async {
            // A partial chunk must be able to commit while workers wait on slower files.
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(25)) }
                catch { return }
                flush()
            }
        }

        func flush() {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return }
            let finished = pending.withLock { pending in
                defer { pending = [] }
                return pending
            }
            guard !finished.isEmpty else { return }
            let encoder = JSONEncoder()
            let entries = finished.compactMap { entry -> (key: AnalysisCacheKey, payload: Data)? in
                guard !Task.isCancelled,
                      entry.metadata.captureTimeAssumesLocalZone != true || TimeZone.current.identifier == zone,
                      let payload = try? encoder.encode(CatalogCacheEntry(timeZone: zone, metadata: entry.metadata)),
                      SourceFingerprint(entry.file) == entry.source else { return nil }
                return (entry.key, payload)
            }
            try? cache.put(entries, generation: generation, deadline: deadline)
        }
    }

    /// Returns the subset of `files` that do not currently have a valid cached metadata entry.
    /// Uses a single lock-free cache lookup without touching LRU or decoding any media files.
    package static func uncachedFiles(_ files: [URL], cache: AnalysisCache? = .shared) -> [URL] {
        guard !files.isEmpty else { return [] }
        guard let cache else { return files }
        let cacheableFiles = files.filter {
            !MediaFormats.isMatroska($0) && (MediaFormats.isVideo($0) || MediaFormats.isStill($0))
        }
        guard !cacheableFiles.isEmpty else { return files }
        let keys = catalogKeys(for: cacheableFiles)
        guard !keys.isEmpty, let snapshot = try? cache.get(Array(keys.values.map(\.key)), touchLRU: false) else {
            return files
        }
        let zone = TimeZone.current.identifier
        let decoder = JSONDecoder()
        var cached = Set<URL>()
        cached.reserveCapacity(keys.count)
        for (file, lookup) in keys {
            guard !Task.isCancelled else { break }
            guard let data = snapshot.hits[lookup.key],
                  SourceFingerprint(file) == lookup.source,
                  let entry = try? decoder.decode(CatalogCacheEntry.self, from: data),
                  entry.metadata.captureTimeAssumesLocalZone != true || entry.timeZone == zone else {
                continue
            }
            cached.insert(file)
        }
        return files.filter { !cached.contains($0) }
    }

    /// With `readOnly`, cached entries are used but nothing on disk is created or changed.
    package static func readCatalog(
        _ files: [URL], cache: AnalysisCache? = .shared, readOnly: Bool = false,
        reader: @escaping @Sendable (URL) async throws -> MediaMetadata = { try await read($0) }
    ) async throws -> [URL: MediaMetadata] {
        try await withinDeadline(.seconds(20)) { deadline in
            let zone = TimeZone.current.identifier
            let cacheableFiles = cache == nil ? [] : files.filter {
                !MediaFormats.isMatroska($0) && (MediaFormats.isVideo($0) || MediaFormats.isStill($0))
            }
            let (keys, generation, hits) = lookUp(cacheableFiles, in: cache, readOnly: readOnly)
            try Task.checkCancellation()
            var results: [URL: MediaMetadata] = [:]
            if !hits.isEmpty {
                let decoder = JSONDecoder()
                for (file, lookup) in keys {
                    try Task.checkCancellation()
                    guard let data = hits[lookup.key], SourceFingerprint(file) == lookup.source,
                          let entry = try? decoder.decode(CatalogCacheEntry.self, from: data),
                          entry.metadata.captureTimeAssumesLocalZone != true || entry.timeZone == zone else { continue }
                    results[file] = entry.metadata
                    if MediaFormats.isVideo(file), !MediaFormats.isMatroska(file) {
                        CameraStabilisation.seed(entry.metadata.cameraStabilisation, for: file, revision: lookup.source)
                    }
                }
            }

            let misses = files.filter { results[$0] == nil }
            guard !misses.isEmpty else { return results }
            let writer: CatalogCacheWriter? = if let cache, let generation {
                CatalogCacheWriter(cache: cache, generation: generation, zone: zone, deadline: deadline)
            } else {
                nil
            }
            return try await withThrowingTaskGroup(of: [URL: MediaMetadata].self) { group in
                let workers = min(misses.count, max(4, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
                let next = OSAllocatedUnfairLock(initialState: 0)
                if let writer {
                    group.addTask {
                        await writer.flushPeriodically()
                        return [:]
                    }
                }
                for _ in 0..<workers {
                    group.addTask {
                        var batch: [URL: MediaMetadata] = [:]
                        while true {
                            let index = next.withLock { next in
                                defer { next += 1 }
                                return next
                            }
                            guard index < misses.count else { break }
                            try Task.checkCancellation()
                            let file = misses[index]
                            let metadata = try await reader(file)
                            try Task.checkCancellation()
                            batch[file] = metadata
                            if let writer, let lookup = keys[file], metadata.pixelSize != nil,
                               !MediaFormats.isVideo(file) || (metadata.duration != nil && metadata.audioTracks != nil) {
                                writer.append(metadata, for: file, lookup: lookup)
                            }
                        }
                        return batch
                    }
                }
                // The periodic writer stays alive until every reader finishes.
                for _ in 0..<workers {
                    if let batch = try await group.next() {
                        results.merge(batch) { existing, _ in existing }
                    }
                }
                try Task.checkCancellation()
                await writer?.flush()
                group.cancelAll()
                return results
            }
        }
    }

    private typealias CatalogKeys = [URL: (source: SourceFingerprint, key: AnalysisCacheKey)]

    /// `generation` is nil when results must not be written back: no cache, read-only access, a failed lookup, or a
    /// cache cleared since the scan began.
    private static func lookUp(
        _ files: [URL], in cache: AnalysisCache?, readOnly: Bool
    ) -> (keys: CatalogKeys, generation: String?, hits: [AnalysisCacheKey: Data]) {
        guard let cache, !files.isEmpty else { return ([:], nil, [:]) }
        if readOnly {
            let keys = catalogKeys(for: files)
            return (keys, nil, cache.peek(keys.values.map(\.key)))
        }
        var keys: CatalogKeys = [:]
        let snapshot = try? cache.withSession { session -> AnalysisCache.Snapshot? in
            // Fence this scan before walking the files, which may take time on a remote volume.
            let generation = try session.generation()
            keys = catalogKeys(for: files)
            let snapshot = try session.get(keys.values.map(\.key))
            return snapshot.generation == generation ? snapshot : nil
        }
        return (keys, snapshot?.generation, snapshot?.hits ?? [:])
    }

    private static func catalogKeys(for files: [URL]) -> CatalogKeys {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        // Bump the reader revision when derivation or payload semantics change.
        let version = "macOS-\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)-rev5"
        var keys: CatalogKeys = [:]
        keys.reserveCapacity(files.count)
        for start in stride(from: 0, to: files.count, by: 256) {
            guard !Task.isCancelled else { break }
            let chunk = Array(files[start..<min(start + 256, files.count)])
            let lookups = concurrentMap(chunk, width: 4) { file -> (source: SourceFingerprint, key: AnalysisCacheKey)? in
                guard let source = SourceFingerprint(file),
                      let key = try? AnalysisCacheKey(
                          source: source, featureID: "media.metadata", modelID: "native-reader", modelVersion: version,
                          parameters: ["ext": file.pathExtension.lowercased()], schemaVersion: 1
                      ) else { return nil }
                return (source, key)
            }
            for (file, lookup) in zip(chunk, lookups) {
                if let lookup { keys[file] = lookup }
            }
        }
        return keys
    }

    private static func withinDeadline<Value: Sendable>(
        _ timeout: Duration, operation: @escaping @Sendable (ContinuousClock.Instant) async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        let timeoutError = LuttyError.message("Reading media metadata timed out.")
        guard clock.now < deadline else { throw timeoutError }

        let (results, continuation) = AsyncThrowingStream<Value, Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let worker = Task.detached(priority: .utility) {
            defer { continuation.finish() }
            guard !Task.isCancelled, clock.now < deadline else { return }
            do {
                let result = try await operation(deadline)
                guard !Task.isCancelled, clock.now < deadline else { return }
                continuation.yield(result)
            } catch {
                guard !Task.isCancelled, clock.now < deadline else { return }
                continuation.finish(throwing: error)
            }
        }
        let timer = Task {
            try await clock.sleep(until: deadline)
            worker.cancel()
            continuation.finish()
        }
        defer {
            continuation.finish()
            worker.cancel()
            timer.cancel()
        }

        let result = try await withTaskCancellationHandler {
            var iterator = results.makeAsyncIterator()
            return try await iterator.next()
        } onCancel: {
            worker.cancel()
            timer.cancel()
            continuation.finish()
        }
        try Task.checkCancellation()
        guard let result else { throw timeoutError }
        return result
    }

    private static func readFile(_ source: URL) async -> MediaMetadata {
        var result = MediaMetadata()
        guard source.isFileURL, !Task.isCancelled else { return result }
        let file = source.mediaFile.resolvingSymlinksInPath()
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .creationDateKey, .fileSizeKey]),
              values.isRegularFile == true, !Task.isCancelled else { return result }
        result.fileCreationDate = validDate(values.creationDate)
        if let size = values.fileSize, size >= 0 { result.fileSize = Int64(size) }

        if MediaFormats.isVideo(source), !MediaFormats.isMatroska(source) {
            return await readVideo(file, original: source, startingWith: result)
        }
        if MediaFormats.isStill(source) {
            return readStill(file, startingWith: result)
        }
        return result
    }

    private static func readStill(_ file: URL, startingWith metadata: MediaMetadata) -> MediaMetadata {
        var result = metadata
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard !Task.isCancelled,
              let source = CGImageSourceCreateWithURL(file as CFURL, options),
              !Task.isCancelled,
              let properties = CGImageSourceCopyPropertiesAtIndex(
                source, CGImageSourceGetPrimaryImageIndex(source), options
              ) as? [String: Any] else { return result }
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        let gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any]
        if let original = text(exif?[kCGImagePropertyExifDateTimeOriginal as String]) {
            let offset = text(exif?[kCGImagePropertyExifOffsetTimeOriginal as String])
            let capture = exifCaptureDate(original, offset: offset)
            result.captureDate = capture?.date
            result.utcOffsetSeconds = capture?.offset
            result.captureTimeAssumesLocalZone = capture.map { $0.offset == nil }
        }
        result.make = text(tiff?[kCGImagePropertyTIFFMake as String])
        result.model = text(tiff?[kCGImagePropertyTIFFModel as String])
        result.lens = text(exif?[kCGImagePropertyExifLensModel as String])
        result.iso = positive((exif?[kCGImagePropertyExifISOSpeedRatings as String] as? [Any])?.first)
        result.shutterSeconds = positive(exif?[kCGImagePropertyExifExposureTime as String])
        result.aperture = positive(exif?[kCGImagePropertyExifFNumber as String])
        result.focalLength = positive(exif?[kCGImagePropertyExifFocalLength as String])
        if let latitude = gpsCoordinate(gps?[kCGImagePropertyGPSLatitude as String],
                                        reference: gps?[kCGImagePropertyGPSLatitudeRef as String],
                                        positive: "N", negative: "S"),
           let longitude = gpsCoordinate(gps?[kCGImagePropertyGPSLongitude as String],
                                         reference: gps?[kCGImagePropertyGPSLongitudeRef as String],
                                         positive: "E", negative: "W"),
           let location = validLocation(latitude, longitude) {
            result.latitude = location.latitude
            result.longitude = location.longitude
        }
        if let width = dimension(properties[kCGImagePropertyPixelWidth as String]),
           let height = dimension(properties[kCGImagePropertyPixelHeight as String]) {
            let orientation = properties[kCGImagePropertyOrientation as String] as? Int
                ?? tiff?[kCGImagePropertyTIFFOrientation as String] as? Int ?? 1
            let rotated = (5...8).contains(orientation)
            result.pixelSize = .init(width: rotated ? height : width, height: rotated ? width : height)
        }
        return result
    }

    private static func readVideo(_ file: URL, original: URL, startingWith metadata: MediaMetadata) async -> MediaMetadata {
        let asset = AVURLAsset(url: file, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
        ])
        var result = await withTaskCancellationHandler {
            await readVideo(asset, startingWith: metadata)
        } onCancel: {
            asset.cancelLoading()
        }
        if result.latitude == nil, !Task.isCancelled, let text = try? MP4Location.read(file),
           let location = iso6709Location(text) {
            result.latitude = location.latitude
            result.longitude = location.longitude
        }
        if !Task.isCancelled {
            result.cameraStabilisation = await CameraStabilisation.read(original)
            if MP4Location.hasDroneTrack(file) { result.hasDroneData = true }
        }
        // AVFoundation names no camera for a Sony clip.
        guard result.make == nil, !Task.isCancelled, let sony = try? await SonyClipInfo.read(file) else { return result }
        return adding(sony, to: result)
    }

    private static func adding(_ sony: SonyClipInfo, to metadata: MediaMetadata) -> MediaMetadata {
        var result = metadata
        // As in the EXIF data of Sony stills, so both count as one camera.
        result.make = sony.manufacturer.map { $0 == "Sony" ? "SONY" : $0 }
        result.model = result.model ?? sony.model
        result.lens = sony.lens
        result.iso = sony.iso.map(Double.init)
        result.shutterSeconds = sony.shutterSeconds
        result.aperture = sony.aperture.map { ($0 * 10).rounded() / 10 }
        result.focalLength = sony.focalLengthMillimetres.map { ($0 * 10).rounded() / 10 }
        result.pictureProfile = sony.pictureProfile
        return result
    }

    private static func readVideo(_ asset: AVURLAsset, startingWith metadata: MediaMetadata) async -> MediaMetadata {
        var result = metadata
        guard !Task.isCancelled else { return result }
        let items = (try? await asset.load(.metadata)) ?? []
        guard !Task.isCancelled else { return result }

        if let capture = await captureDate(in: items, asset: asset) {
            result.captureDate = capture.date
            result.utcOffsetSeconds = capture.offset
            result.captureTimeAssumesLocalZone = capture.assumesLocalZone
        }
        let locations: [AVMetadataIdentifier] = [
            .quickTimeMetadataLocationISO6709, .quickTimeUserDataLocationISO6709, .identifier3GPUserDataLocation,
        ]
        if let location = await firstMetadata(in: items, identifiers: locations, parse: iso6709Location) {
            result.latitude = location.latitude
            result.longitude = location.longitude
        }
        result.make = await firstMetadata(in: items, identifiers: [.quickTimeMetadataMake, .quickTimeUserDataMake])
        result.model = await firstMetadata(in: items, identifiers: [.quickTimeMetadataModel, .quickTimeUserDataModel])

        guard !Task.isCancelled else { return result }
        if let duration = try? await asset.load(.duration), duration.isNumeric,
           duration.seconds.isFinite, duration.seconds >= 0 {
            result.duration = duration.seconds
        }
        guard !Task.isCancelled else { return result }
        if let video = try? await asset.loadTracks(withMediaType: .video).first, !Task.isCancelled {
            if let (size, transform) = try? await video.load(.naturalSize, .preferredTransform) {
                result.pixelSize = orientedSize(size, transform: transform)
            }
            if !Task.isCancelled, let fps = try? await video.load(.nominalFrameRate), fps.isFinite, fps > 0 {
                result.frameRate = Double(fps)
            }
            if !Task.isCancelled, let formats = try? await video.load(.formatDescriptions),
               formats.contains(where: {
                   CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_TransferFunction) is String
               }) {
                result.transfer = VideoTransfer.of(formats)
            }
        }

        guard !Task.isCancelled, let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return result }
        var audio: [MediaMetadata.AudioTrack] = []
        for track in tracks {
            guard !Task.isCancelled else { return result }
            let format = try? await track.load(.formatDescriptions).first
            audio.append(.init(id: track.trackID, channels: AudioEditing.channelCount(of: format),
                               channelLabels: AudioEditing.channelLabels(for: format)))
        }
        result.audioTracks = audio
        return result
    }

    private typealias Capture = (date: Date, offset: Int?)
    private typealias VideoCapture = (date: Date, offset: Int?, assumesLocalZone: Bool)
    private typealias Location = (latitude: Double, longitude: Double)

    private static func captureDate(in items: [AVMetadataItem], asset: AVURLAsset) async -> VideoCapture? {
        let identifiers: [AVMetadataIdentifier] = [
            .quickTimeMetadataCreationDate, .quickTimeUserDataCreationDate, .isoUserDataDate,
        ]
        for identifier in identifiers {
            for item in items where item.identifier == identifier {
                guard !Task.isCancelled else { return nil }
                if let capture = await captureDate(from: item) { return capture }
            }
        }
        guard !Task.isCancelled, let item = try? await asset.load(.creationDate) else { return nil }
        return await captureDate(from: item)
    }

    private static func captureDate(from item: AVMetadataItem) async -> VideoCapture? {
        guard !Task.isCancelled else { return nil }
        // Reading dateValue first loses the offset from a QuickTime ISO 8601 string.
        if let raw = try? await item.load(.stringValue) {
            return quickTimeCaptureDate(raw).map { ($0.date, $0.offset, $0.offset == nil) }
        }
        guard !Task.isCancelled, let date = validDate(try? await item.load(.dateValue)) else { return nil }
        return (date, nil, false)
    }

    private static func firstMetadata<Value>(in items: [AVMetadataItem], identifiers: [AVMetadataIdentifier],
                                             parse: (String) -> Value?) async -> Value? {
        for identifier in identifiers {
            for item in items where item.identifier == identifier {
                guard !Task.isCancelled else { return nil }
                if let string = text(try? await item.load(.stringValue)), let value = parse(string) { return value }
            }
        }
        return nil
    }

    private static func firstMetadata(in items: [AVMetadataItem], identifiers: [AVMetadataIdentifier]) async -> String? {
        await firstMetadata(in: items, identifiers: identifiers) { $0 }
    }

    static func quickTimeCaptureDate(_ raw: String) -> (date: Date, offset: Int?)? {
        let string = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard string.utf8.count <= 36,
              let match = string.wholeMatch(of: #/([0-9]{4}-[0-9]{2}-[0-9]{2})[T ]([0-9]{2}:[0-9]{2}:[0-9]{2})(\.[0-9]{1,9})?(?: ?(Z|[+-][0-9]{2}:?[0-9]{2}))?/#),
              let capture = wallDate("\(match.1)T\(match.2)", format: "yyyy-MM-dd'T'HH:mm:ss",
                                     offset: match.4.map { String($0) }) else { return nil }
        let fraction = match.3.flatMap { Double("0\($0)") } ?? 0
        return (capture.date.addingTimeInterval(fraction), capture.offset)
    }

    static func exifCaptureDate(_ string: String, offset: String?) -> (date: Date, offset: Int?)? {
        wallDate(string, format: "yyyy:MM:dd HH:mm:ss", offset: offset)
    }

    private static func wallDate(_ string: String, format: String, offset: String?) -> Capture? {
        guard string.utf8.count == 19 else { return nil }
        var zone = TimeZone.current
        var explicitOffset: Int?
        if let offset {
            guard let seconds = utcOffset(offset), let fixed = TimeZone(secondsFromGMT: seconds) else { return nil }
            zone = fixed
            explicitOffset = seconds
        }
        let key = WallDateFormat(format: format, zone: zone)
        // Building a formatter costs far more than using one.
        let date = wallDateFormatters.withLockUnchecked { formatters -> Date? in
            let formatter: DateFormatter
            if let cached = formatters[key] {
                formatter = cached
            } else {
                formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.timeZone = zone
                formatter.dateFormat = format
                if formatters.count >= 32 { formatters.removeAll() }
                formatters[key] = formatter
            }
            guard let date = formatter.date(from: string), formatter.string(from: date) == string else { return nil }
            return date
        }
        guard let date else { return nil }
        return (date, explicitOffset)
    }

    private struct WallDateFormat: Hashable {
        let format: String
        let zone: TimeZone
    }

    private static let wallDateFormatters = OSAllocatedUnfairLock(uncheckedState: [WallDateFormat: DateFormatter]())

    private static func utcOffset(_ string: String) -> Int? {
        if string == "Z" { return 0 }
        guard string.utf8.count == 5 || string.utf8.count == 6,
              let match = string.wholeMatch(of: #/([+-])([0-9]{2}):?([0-9]{2})/#),
              let hours = Int(match.2), let minutes = Int(match.3), minutes < 60 else { return nil }
        let seconds = (hours * 60 + minutes) * 60
        return match.1 == "-" ? -seconds : seconds
    }

    static func iso6709Location(_ string: String) -> (latitude: Double, longitude: Double)? {
        // QuickTime uses signed decimal degrees, optionally followed by signed altitude and a slash.
        guard string.utf8.count <= 128,
              let match = string.wholeMatch(of: #/([+-][0-9]{2}(?:\.[0-9]+)?)([+-][0-9]{3}(?:\.[0-9]+)?)(?:[+-][0-9]+(?:\.[0-9]+)?)?\/?/#),
              let latitude = Double(match.1), let longitude = Double(match.2) else { return nil }
        return validLocation(latitude, longitude)
    }

    private static func gpsCoordinate(_ value: Any?, reference: Any?, positive: String, negative: String) -> Double? {
        guard let value = number(value), let reference = text(reference)?.uppercased() else { return nil }
        if reference == negative { return -abs(value) }
        return reference == positive && value >= 0 ? value : nil
    }

    private static func validLocation(_ latitude: Double, _ longitude: Double) -> Location? {
        guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude),
              (-180...180).contains(longitude) else { return nil }
        return (latitude, longitude)
    }

    private static func orientedSize(_ size: CGSize, transform: CGAffineTransform) -> MediaMetadata.PixelSize? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty].allSatisfy(\.isFinite)
        else { return nil }
        let determinant = transform.a * transform.d - transform.b * transform.c
        guard determinant.isFinite, determinant != 0 else { return nil }
        let bounds = CGRect(origin: .zero, size: size).applying(transform).integral
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0,
              bounds.width <= CGFloat(Int32.max), bounds.height <= CGFloat(Int32.max) else { return nil }
        return .init(width: Int(bounds.width), height: Int(bounds.height))
    }

    private static func dimension(_ value: Any?) -> Int? {
        guard let value = number(value), value > 0, value <= Double(Int32.max) else { return nil }
        return Int(exactly: value)
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    private static func positive(_ value: Any?) -> Double? { number(value).flatMap { $0 > 0 ? $0 : nil } }

    private static func text(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
        else { return nil }
        return text
    }

    private static func validDate(_ date: Date?) -> Date? {
        guard let date, date.timeIntervalSinceReferenceDate.isFinite else { return nil }
        return date
    }
}
