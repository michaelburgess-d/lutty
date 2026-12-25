import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import LuttyFoundation
import ImageIO

public enum PreviewMedia {
    public struct Poster: Sendable {
        public let image: CIImage
        public let time: Double?
    }

    /// Returns the default input profile for a media file when opening or resetting edits.
    /// A still never develops as video log: it stays Display unless it is a Sony RAW whose folder default
    /// is RAW scene development. For video an explicit inherited input wins, then the log profile the
    /// camera tagged (Apple Log, Sony S-Log3), then the bundled-sample names. `detected` defaults to what
    /// `CameraLogTags` has recorded for the file, so library grades, exports and resets agree with the
    /// viewer once the file has been opened.
    public static func defaultInput(for source: URL, inherited: InputProfile?,
                                    detected: InputProfile?? = nil) -> InputProfile {
        guard GradeEngine.isVideo(source) else { return inherited?.supported(for: source) ?? .display }
        let tagged: InputProfile? = (detected ?? CameraLogTags.shared.profile(for: source)) ?? nil
        return (inherited ?? tagged ?? MediaFiles.input(for: source)).supported(for: source)
    }

    /// Log profiles read from video format descriptions and Sony's in-file metadata, keyed by file.
    /// `defaultInput` is synchronous, while reading them is not. The viewer records each tag when it opens a
    /// clip, and library ingest, batch export, Unify, generation and the CLI call `inspect` first, so a
    /// clip nobody has opened gets the same default the viewer would give it.
    ///
    /// Each record keeps the file revision (`UnifyFileFingerprint`) it was read from. `inspect` reads the
    /// file again when the file at that path has changed, for example a clip replaced with an untagged
    /// export of the same name, and keeps the last known tag while the file is missing. Synchronous lookups
    /// never touch the disk, so they are safe on the main actor.
    public final class CameraLogTags: @unchecked Sendable {
        public static let shared = CameraLogTags()

        /// A recorded tag. `revision` is nil when it is unknown (a tag the viewer recorded from descriptions
        /// it had already loaded, or a read that failed), so the next `inspect` reads the file again.
        public struct Record: Codable, Equatable, Sendable {
            public var profile: InputProfile?
            public var revision: UnifyFileFingerprint?
            /// `SonyClipInfo.currentDetectorVersion` when the tag was read. Older or nil: read the file again.
            var detector: Int?
            /// True when the clip itself names no curve, so the tag comes from the Sony XML beside it, if there is one.
            var usesSidecar: Bool?
            var sidecar: UnifyFileFingerprint?

            public init(profile: InputProfile?, revision: UnifyFileFingerprint?) {
                self.profile = profile
                self.revision = revision
                detector = revision == nil ? nil : SonyClipInfo.currentDetectorVersion
            }

            init(_ tag: SonyLogTag, revision: UnifyFileFingerprint?) {
                self.init(profile: tag.profile, revision: revision)
                usesSidecar = tag.usesSidecar ? true : nil
                sidecar = tag.sidecar
            }

            /// True while the file, the detector and any sidecar are those this tag was read with.
            func isCurrent(for source: URL, revision: UnifyFileFingerprint) -> Bool {
                self.revision == revision && detector == SonyClipInfo.currentDetectorVersion
                    && (usesSidecar != true || SonySidecar.find(for: source)?.revision == sidecar)
            }
        }

        /// Twice the library limit, so reading the files a full library is missing cannot evict the ones it already has.
        static let defaultRecordLimit = 2 * MediaFiles.limit
        private static let concurrentReads = 4
        private let lock = NSLock()
        private var recordLimit = CameraLogTags.defaultRecordLimit
        private var records: [URL: Record] = [:]
        private var insertionOrder: [URL] = []
        private var orderHead = 0

        public init() {}

        /// The recorded profile: `nil` when the file has not been inspected, `.some(nil)` when it has no tag.
        public func profile(for source: URL) -> InputProfile?? {
            lock.withLock { records[source.standardizedFileURL].map(\.profile) }
        }

        /// The full record, as `inspect` stored it.
        public func record(for source: URL) -> Record? {
            lock.withLock { records[source.standardizedFileURL] }
        }

        /// Records the tag and returns true when the profile differs from what was known.
        @discardableResult
        public func record(_ profile: InputProfile?, for source: URL, revision: UnifyFileFingerprint? = nil) -> Bool {
            lock.withLock {
                let key = source.standardizedFileURL
                let known = records[key]
                // A tag recorded without a revision (the viewer's descriptions) keeps the revision of an equal record.
                let updated = if revision == nil, let known, known.profile == profile { known }
                    else { Record(profile: profile, revision: revision) }
                let changed = known.map { $0.profile != updated.profile } ?? true
                insertLocked(updated, for: key)
                return changed
            }
        }

        /// Records a tag from `tag(of:descriptions:)` and returns true when the profile differs from what was known.
        @discardableResult
        public func record(_ tag: Record, for source: URL) -> Bool { store(tag, for: source) }

        /// The current tag of a clip whose format descriptions the viewer has already loaded, without recording it. The
        /// descriptions never name a Sony profile, so Sony's own metadata is read too, off the caller's actor.
        public func tag(of source: URL, descriptions: [CMFormatDescription]) async -> Record {
            let known = record(for: source)
            let tagged = GradeEngine.detectedLogProfile(in: descriptions)
            guard !MediaFormats.isMatroska(source), let (revision, isCurrent) = await Self.state(of: source, known: known) else {
                return Record(profile: tagged, revision: nil)
            }
            if let known, isCurrent { return known }
            if let tagged { return Record(profile: tagged, revision: revision) }
            guard let sony = try? await SonyLogTag.read(source) else {
                return Record(profile: known?.profile?.usesSonyCodeValues == true ? known?.profile : nil, revision: nil)
            }
            let stable = await Self.revision(of: source) == revision
            return Record(sony, revision: stable ? revision : nil)
        }

        /// Adds a record saved earlier (a CLI workspace) unless this process already knows the file.
        public func seed(_ record: Record, for source: URL) {
            lock.withLock {
                let key = source.standardizedFileURL
                if records[key] == nil { insertLocked(record, for: key) }
            }
        }

        /// `seed(_:for:)` for a whole workspace, with room for every record.
        public func seed(_ saved: [(source: URL, record: Record)]) {
            reserve(saved.count)
            let keyed = saved.map { (key: $0.source.standardizedFileURL, record: $0.record) }
            lock.withLock {
                for (key, record) in keyed where records[key] == nil { insertLocked(record, for: key) }
            }
        }

        /// Raises the record limit to twice `count`. A request of `count` files then keeps all of its own tags.
        public func reserve(_ count: Int) {
            lock.withLock { recordLimit = max(recordLimit, 2 * count) }
        }

        /// The tag of the file at `source` as it is now. Reads the format descriptions, and Sony's metadata when they
        /// name no log profile, only when the file was never inspected or has changed at the same path; a missing or
        /// unreadable file keeps its last known tag (or none). Stills and Matroska files have no tag. Runs off the caller's actor.
        @discardableResult
        public func inspect(_ source: URL) async -> Record {
            await read(source)
        }

        /// Inspects files, reading at most four at a time, and returns the files whose profile changed in the
        /// order given. Reading in parallel is safe only while `read` never blocks its thread: it loads track
        /// properties asynchronously and must not read samples, which can hang when several run at once.
        @discardableResult
        public func inspect(_ sources: [URL]) async -> [URL] {
            await inspect(sources, beforeRead: nil)
        }

        @discardableResult
        package func inspect(_ sources: [URL], beforeRead: (@Sendable (URL) async throws -> Void)?) async -> [URL] {
            var seen = Set<URL>()
            let pending = sources.filter {
                !Task.isCancelled && GradeEngine.isVideo($0) && seen.insert($0.standardizedFileURL).inserted
                    && !isCurrent($0)
            }
            guard !pending.isEmpty else { return [] }
            reserve(sources.count)
            var changed = [Bool](repeating: false, count: pending.count)
            await withTaskGroup(of: (index: Int, changed: Bool).self) { group in
                for (index, source) in pending.enumerated() {
                    if index >= Self.concurrentReads, let result = await group.next() {
                        changed[result.index] = result.changed
                    }
                    if Task.isCancelled { break }
                    group.addTask {
                        let before = self.profile(for: source)
                        let after = await self.read(source, beforeRead: beforeRead).profile
                        return (index, !Task.isCancelled && (before.map { $0 != after } ?? true))
                    }
                }
                for await result in group { changed[result.index] = result.changed }
            }
            return pending.indices.filter { changed[$0] }.map { pending[$0] }
        }

        /// `inspect(_:)` for a caller that keeps no tags of its own (a project package). Tags read by an earlier
        /// process come from `cache`, keyed by file revision, and newly read ones are added unless `readOnly`.
        package func inspect(_ sources: [URL], cache: AnalysisCache?, readOnly: Bool) async {
            let unknown = sources.filter {
                GradeEngine.isVideo($0) && !MediaFormats.isMatroska($0) && record(for: $0)?.revision == nil
            }
            guard let cache, !unknown.isEmpty else {
                await inspect(sources)
                return
            }
            let os = ProcessInfo.processInfo.operatingSystemVersion
            // Bump the revision when tag detection or the payload changes.
            let version = "macOS-\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)-rev2"
                + "-sony\(SonyClipInfo.currentDetectorVersion)"
            let keys = concurrentMap(unknown) { source in
                SourceFingerprint(source).flatMap {
                    try? AnalysisCacheKey(source: $0, featureID: "media.cameraLogTag", modelID: "native-reader",
                                          modelVersion: version, parameters: [String: String](), schemaVersion: 1)
                }
            }
            let snapshot = readOnly ? nil : try? cache.get(keys.compactMap { $0 }, touchLRU: false)
            let hits = readOnly ? cache.peek(keys.compactMap { $0 }) : snapshot?.hits ?? [:]
            let decoder = JSONDecoder()
            let found = zip(unknown, keys).compactMap { source, key -> (source: URL, record: Record)? in
                guard let key, let data = hits[key],
                      let record = try? decoder.decode(Record.self, from: data) else { return nil }
                return (source, record)
            }
            seed(found)
            await inspect(sources)
            guard !readOnly, let snapshot, !Task.isCancelled else { return }
            // The key covers the clip and not a Sony XML beside it, so a saved tag can be out of date. Save what was read
            // again as well as what is new.
            let saved = Dictionary(found.map { ($0.source, $0.record) }, uniquingKeysWith: { first, _ in first })
            let encoder = JSONEncoder()
            let read = zip(unknown, keys).compactMap { source, key -> (key: AnalysisCacheKey, payload: Data)? in
                guard let key, let record = self.record(for: source), record.revision != nil, record != saved[source],
                      let payload = try? encoder.encode(record) else { return nil }
                return (key, payload)
            }
            try? cache.put(read, generation: snapshot.generation)
        }

        /// True when the recorded tag was read from the file as it is now.
        private func isCurrent(_ source: URL) -> Bool {
            guard let record = record(for: source), record.revision != nil,
                  let revision = UnifyFileFingerprint.resolved(source) else { return false }
            return record.isCurrent(for: source, revision: revision)
        }

        private static func revision(of source: URL) async -> UnifyFileFingerprint? {
            await state(of: source, known: nil)?.revision
        }

        /// The file's revision, and whether `known` still holds for the file and any sidecar.
        /// Runs on a dispatch queue because `stat` can block for a long time on a network volume.
        private static func state(of source: URL, known: Record?) async -> (revision: UnifyFileFingerprint, isCurrent: Bool)? {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let revision = UnifyFileFingerprint.resolved(source)
                    continuation.resume(returning: revision.map { ($0, known?.isCurrent(for: source, revision: $0) == true) })
                }
            }
        }

        private func read(_ source: URL, beforeRead: (@Sendable (URL) async throws -> Void)? = nil) async -> Record {
            let known = record(for: source)
            let unread = Record(profile: known?.profile, revision: nil)
            guard !Task.isCancelled else { return known ?? unread }
            guard GradeEngine.isVideo(source), !MediaFormats.isMatroska(source) else {
                let none = Record(profile: nil, revision: nil)
                if known != none { store(none, for: source) }
                return none
            }
            guard let (revision, isCurrent) = await Self.state(of: source, known: known) else {
                // Missing: keep what was known until the file returns.
                if let known { return known }
                let none = Record(profile: nil, revision: nil)
                store(none, for: source)
                return none
            }
            if let known, isCurrent { return known }
            let tag: SonyLogTag
            do {
                try await beforeRead?(source)
                try Task.checkCancellation()
                let asset = AVURLAsset(url: source.mediaFile)
                let tagged: InputProfile? = try await withTaskCancellationHandler {
                    try Task.checkCancellation()
                    guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
                    try Task.checkCancellation()
                    return try await GradeEngine.detectedLogProfile(track)
                } onCancel: {
                    asset.cancelLoading()
                }
                try Task.checkCancellation()
                tag = if let tagged { SonyLogTag(profile: tagged) } else { try await SonyLogTag.read(source) }
            } catch {
                if Task.isCancelled { return known ?? unread }
                // Unreadable now (for example still being copied): keep the last tag and try again next time.
                store(unread, for: source)
                return unread
            }
            // A file replaced while it was read is read again next time.
            let stable = await Self.revision(of: source) == revision
            let result = Record(tag, revision: stable ? revision : nil)
            store(result, for: source)
            return result
        }

        @discardableResult
        private func store(_ record: Record, for source: URL) -> Bool {
            lock.withLock {
                let key = source.standardizedFileURL
                let changed = records[key].map { $0.profile != record.profile } ?? true
                insertLocked(record, for: key)
                return changed
            }
        }

        // Bounded FIFO eviction keeps memory capped across very large folders and long sessions.
        private func insertLocked(_ record: Record, for key: URL) {
            let isNew = records[key] == nil
            records[key] = record
            guard isNew else { return }
            insertionOrder.append(key)
            while records.count > recordLimit, orderHead < insertionOrder.count {
                let oldest = insertionOrder[orderHead]
                orderHead += 1
                records.removeValue(forKey: oldest)
            }
            if orderHead >= 512 && orderHead * 2 >= insertionOrder.count {
                insertionOrder.removeFirst(orderHead)
                orderHead = 0
            }
        }
    }

    /// Uses the embedded photo thumbnail when available, or the first displayed video frame.
    public static func poster(from source: URL, longEdge: Int = 320) async throws -> Poster {
        guard longEdge > 0 else { throw LuttyError.message("Preview size must be positive.") }
        try Task.checkCancellation()
        if GradeEngine.isVideo(source) {
            let frame = try await VideoScrubber(source: source, longEdge: longEdge).frame(at: 0, precision: .exact)
            return Poster(image: frame.image, time: frame.time)
        }
        guard GradeEngine.isStill(source),
              let imageSource = CGImageSourceCreateWithURL(source.mediaFile as CFURL, nil) else {
            throw LuttyError.message("Could not open a preview for \(source.lastPathComponent).")
        }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let index = CGImageSourceGetPrimaryImageIndex(imageSource)
        if let embedded = CGImageSourceCreateThumbnailAtIndex(imageSource, index, options as CFDictionary) {
            return Poster(image: scaled(CIImage(cgImage: embedded), longEdge: longEdge), time: nil)
        }
        options[kCGImageSourceCreateThumbnailFromImageAlways] = true
        guard let image = CGImageSourceCreateThumbnailAtIndex(imageSource, index, options as CFDictionary) else {
            throw LuttyError.message("Could not decode a preview for \(source.lastPathComponent).")
        }
        return Poster(image: scaled(CIImage(cgImage: image), longEdge: longEdge), time: nil)
    }

    public static func scaled(_ image: CIImage, longEdge: Int) -> CIImage {
        let extent = image.extent
        let edge = max(extent.width, extent.height)
        guard extent.width > 0, extent.height > 0, edge.isFinite, longEdge > 0 else { return image }
        if extent.origin == .zero, edge <= CGFloat(longEdge) { return image }
        let scale = min(1, CGFloat(longEdge) / edge)
        let size = CGSize(width: max(1, (extent.width * scale).rounded()),
                          height: max(1, (extent.height * scale).rounded()))
        return downscale(image, scaleX: size.width / extent.width, scaleY: size.height / extent.height,
                         targetSize: size)
    }

    /// Resamples from a zero origin and clamps source edges during minification.
    public static func downscale(_ image: CIImage, scaleX: CGFloat, scaleY: CGFloat,
                                 targetSize: CGSize? = nil) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0, extent.width.isFinite, extent.height.isFinite,
              scaleX.isFinite, scaleY.isFinite, scaleX > 0, scaleY > 0 else { return image }
        let size = targetSize ?? CGSize(width: extent.width * scaleX, height: extent.height * scaleY)
        let aligned = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let scaled: CIImage
        if scaleX < 1 || scaleY < 1 {
            scaled = aligned.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
                "inputScale": scaleY,
                "inputAspectRatio": scaleX / scaleY,
            ])
        } else {
            scaled = aligned.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        }
        return scaled.cropped(to: CGRect(origin: .zero, size: size))
    }
}
