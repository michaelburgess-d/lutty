import AVFoundation
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import LuttyCore
import LuttyFoundation
import OSLog
import UniformTypeIdentifiers

public extension Notification.Name {
    static let luttySharedHistoryDidChange = Notification.Name("LuttySharedHistoryDidChange")
}

/// One persisted entry in Lutty's app-global Shared list (`shared.json`).
///
/// Field names `id`, `isVideo`, `date` and `edit` follow Lutty Snap's `SentItem` so mobile items
/// can be added later without changing the core shape. File-local fields (`originalPath`,
/// `originalBookmark`, `originalFileSize`, `destinationID`, `destinationName`, `outputPaths`)
/// are optional when decoding so an entry whose original is not on this Mac still loads cleanly.
public struct SharedItem: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var date: Date
    public var isVideo: Bool
    public var originalPath: String?
    public var originalBookmark: Data?
    public var originalFileSize: Int64?
    public var captureDate: Date?
    public var destinationID: String?
    public var destinationName: String?
    public var outputPaths: [String]
    public var projectID: UUID?
    public var projectPath: String?
    /// Filename of the kept original inside `Originals/` beside `shared.json`, if one was saved.
    public var keptCopyFileName: String?
    /// Recorded byte size of the kept copy when stored.
    public var keptCopySize: Int64?
    public var edit: LibrarySnapshot.Edit

    public init(
        id: UUID = UUID(),
        date: Date = Date(),
        isVideo: Bool,
        originalPath: String? = nil,
        originalBookmark: Data? = nil,
        originalFileSize: Int64? = nil,
        captureDate: Date? = nil,
        destinationID: String? = nil,
        destinationName: String? = nil,
        outputPaths: [String] = [],
        projectID: UUID? = nil,
        projectPath: String? = nil,
        keptCopyFileName: String? = nil,
        keptCopySize: Int64? = nil,
        edit: LibrarySnapshot.Edit = LibrarySnapshot.Edit()
    ) {
        self.id = id
        self.date = date
        self.isVideo = isVideo
        self.originalPath = originalPath
        self.originalBookmark = originalBookmark
        self.originalFileSize = originalFileSize
        self.captureDate = captureDate
        self.destinationID = destinationID
        self.destinationName = destinationName
        self.outputPaths = outputPaths
        self.projectID = projectID
        self.projectPath = projectPath
        self.keptCopyFileName = keptCopyFileName
        self.keptCopySize = keptCopySize
        self.edit = edit.withoutBookmark()
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case date
        case isVideo
        case originalPath
        case originalBookmark
        case originalFileSize
        case captureDate
        case destinationID
        case destinationName
        case outputPaths
        case projectID
        case projectPath
        case keptCopyFileName
        case keptCopySize
        case edit
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        date = try container.decode(Date.self, forKey: .date)
        isVideo = try container.decode(Bool.self, forKey: .isVideo)
        originalPath = try container.decodeIfPresent(String.self, forKey: .originalPath)
        originalBookmark = try container.decodeIfPresent(Data.self, forKey: .originalBookmark)
        originalFileSize = try container.decodeIfPresent(Int64.self, forKey: .originalFileSize)
        captureDate = try container.decodeIfPresent(Date.self, forKey: .captureDate)
        destinationID = try container.decodeIfPresent(String.self, forKey: .destinationID)
        destinationName = try container.decodeIfPresent(String.self, forKey: .destinationName)
        outputPaths = try container.decodeIfPresent([String].self, forKey: .outputPaths) ?? []
        projectID = try container.decodeIfPresent(UUID.self, forKey: .projectID)
        projectPath = try container.decodeIfPresent(String.self, forKey: .projectPath)
        keptCopyFileName = try container.decodeIfPresent(String.self, forKey: .keptCopyFileName)
        keptCopySize = try container.decodeIfPresent(Int64.self, forKey: .keptCopySize)
        edit = (try container.decodeIfPresent(LibrarySnapshot.Edit.self, forKey: .edit) ?? LibrarySnapshot.Edit()).withoutBookmark()
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(date, forKey: .date)
        try container.encode(isVideo, forKey: .isVideo)
        try container.encodeIfPresent(originalPath, forKey: .originalPath)
        try container.encodeIfPresent(originalBookmark, forKey: .originalBookmark)
        try container.encodeIfPresent(originalFileSize, forKey: .originalFileSize)
        try container.encodeIfPresent(captureDate, forKey: .captureDate)
        try container.encodeIfPresent(destinationID, forKey: .destinationID)
        try container.encodeIfPresent(destinationName, forKey: .destinationName)
        if !outputPaths.isEmpty {
            try container.encode(outputPaths, forKey: .outputPaths)
        }
        try container.encodeIfPresent(projectID, forKey: .projectID)
        try container.encodeIfPresent(projectPath, forKey: .projectPath)
        try container.encodeIfPresent(keptCopyFileName, forKey: .keptCopyFileName)
        try container.encodeIfPresent(keptCopySize, forKey: .keptCopySize)
        try container.encode(edit.withoutBookmark(), forKey: .edit)
    }

    /// Plain display name for lists and alerts.
    public var displayName: String {
        if let originalPath, !originalPath.isEmpty {
            let name = URL(fileURLWithPath: originalPath).lastPathComponent
            if !name.isEmpty { return name }
        }
        return isVideo ? "Shared Video" : "Shared Photo"
    }

    /// Human-readable destination label, or `nil` when none was recorded (e.g. from another device).
    public var displayDestination: String? {
        if let destinationName {
            let trimmed = destinationName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let destinationID {
            let trimmed = destinationID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    public var normalizedOriginalPath: String? {
        guard let originalPath, !originalPath.isEmpty else { return nil }
        return LibraryPathKey.normalizedFilePath(originalPath)
    }
}

/// Live filesystem availability snapshot for one `SharedItem`, resolved without mounting offline volumes.
public struct ResolvedSharedItem: Equatable, Identifiable, Sendable {
    public var id: UUID { item.id }
    public var item: SharedItem
    /// Resolved URL of the original photo or video (never a finished copy), or `nil` when missing.
    public var resolvedOriginalURL: URL?
    public var isOriginalUnmountedVolume: Bool
    /// Existing finished output files for Show in Finder.
    public var resolvedOutputURLs: [URL]
    /// Resolved `.luttyproj` directory URL if the project still exists on disk.
    public var resolvedProjectURL: URL?
    /// Existing 320 px thumbnail JPEG next to `shared.json`.
    public var thumbnailURL: URL?
    /// Existing kept copy in `Originals/` beside `shared.json`, if present on disk.
    public var keptCopyURL: URL?
    /// Size on disk of `keptCopyURL`, or `nil` when no copy is kept.
    public var keptCopyBytes: Int64?

    public var isOriginalAvailable: Bool { resolvedOriginalURL != nil }
    public var hasKeptCopy: Bool { keptCopyURL != nil }
    public var canOpen: Bool { resolvedOriginalURL != nil || keptCopyURL != nil }
    public var hasOriginalOnThisMac: Bool {
        (item.originalPath?.isEmpty == false) || item.originalBookmark != nil || keptCopyURL != nil
    }

    public init(
        item: SharedItem,
        resolvedOriginalURL: URL?,
        isOriginalUnmountedVolume: Bool,
        resolvedOutputURLs: [URL],
        resolvedProjectURL: URL?,
        thumbnailURL: URL?,
        keptCopyURL: URL? = nil,
        keptCopyBytes: Int64? = nil
    ) {
        self.item = item
        self.resolvedOriginalURL = resolvedOriginalURL
        self.isOriginalUnmountedVolume = isOriginalUnmountedVolume
        self.resolvedOutputURLs = resolvedOutputURLs
        self.resolvedProjectURL = resolvedProjectURL
        self.thumbnailURL = thumbnailURL
        self.keptCopyURL = keptCopyURL
        self.keptCopyBytes = keptCopyBytes
    }
}

/// App-global persistence store for the Shared list (`shared.json`), shared between Lutty and `lutty-cli`.
///
/// Uses `LUTTY_STATE_DIR` when set (which tests and CLI scenarios use), `0o700` directory creation,
/// `0o600` temp-file staging with `fsync` + atomic `rename`, `O_NOFOLLOW` symlink rejection,
/// cross-process `POSIXFileLock`, and damaged-file recovery that sets corrupt files aside while
/// leaving files written by newer Lutty versions untouched. Never writes file paths to logs.
public actor SharedHistoryStore {
    public static let maxEntries = 200
    public static let currentVersion = 1
    public static let maximumFileBytes = 8 * 1024 * 1024
    public static let dedupWindowSeconds: TimeInterval = 60
    public static let thumbnailMaxLongEdge: Int = 320

    public static func defaultBaseDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let path = environment["LUTTY_STATE_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        if environment["LUTTY_CAMERA"] != nil {
            return URL.temporaryDirectory.appending(path: "Lutty Pretend Camera", directoryHint: .isDirectory)
        }
        return URL.applicationSupportDirectory.appending(path: "Lutty", directoryHint: .isDirectory)
    }

    public static func defaultFileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        defaultBaseDirectory(environment: environment).appending(path: "shared.json")
    }

    public static let shared = SharedHistoryStore(file: defaultFileURL())

    public nonisolated let file: URL
    public nonisolated let limit: Int

    public nonisolated var thumbnailsDirectory: URL {
        file.deletingLastPathComponent().appending(path: "shared-thumbnails", directoryHint: .isDirectory)
    }

    public nonisolated var originalsDirectory: URL {
        file.deletingLastPathComponent().appending(path: "Originals", directoryHint: .isDirectory)
    }

    public nonisolated func keptCopyURL(for fileName: String) -> URL? {
        guard !fileName.isEmpty, fileName != ".", fileName != "..", !fileName.contains("/") else {
            return nil
        }
        return originalsDirectory.appending(path: fileName)
    }

    public nonisolated func isInsideOriginalsDirectory(_ url: URL) -> Bool {
        Self.isURL(url, insideDirectory: originalsDirectory)
    }

    private static func isURL(_ url: URL, insideDirectory directory: URL) -> Bool {
        let resolvedFile = LibraryPathKey.normalizedFilePath(
            url.resolvingSymlinksInPath().standardizedFileURL.path
        )
        let resolvedDir = LibraryPathKey.normalizedFolderPath(
            directory.resolvingSymlinksInPath().standardizedFileURL.path
        )
        return resolvedFile.hasPrefix(resolvedDir + "/")
    }

    /// Total bytes across unique kept copies referenced by `entries` (shared copies are counted once).
    public static func totalCopiesBytes(in entries: [ResolvedSharedItem]) -> Int64 {
        var seen: Set<String> = []
        var total: Int64 = 0
        for entry in entries {
            guard let name = entry.item.keptCopyFileName,
                  let bytes = entry.keptCopyBytes,
                  seen.insert(name).inserted else { continue }
            total += bytes
        }
        return total
    }

    private nonisolated var directory: URL { file.deletingLastPathComponent() }
    private nonisolated var lockFile: URL { directory.appending(path: ".\(file.lastPathComponent).lock") }

    private struct DiskDocument: Codable {
        var version: Int
        /// Newest first, matching Lutty Snap's `sent`.
        var sent: [SharedItem]

        init(version: Int = SharedHistoryStore.currentVersion, sent: [SharedItem] = []) {
            self.version = version
            self.sent = sent
        }

        private enum CodingKeys: String, CodingKey {
            case version
            case sent
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let decodedVersion = try container.decode(Int.self, forKey: .version)
            version = decodedVersion
            guard (1...SharedHistoryStore.currentVersion).contains(decodedVersion) else {
                sent = []
                return
            }
            sent = try container.decodeIfPresent([SharedItem].self, forKey: .sent) ?? []
        }
    }

    private enum DiskReadOutcome {
        case missing
        case loaded([SharedItem])
        case unsupportedNewerVersion(Int)
        case invalidFile(String)
        case corrupt(String)
    }

    public init(file: URL, limit: Int = SharedHistoryStore.maxEntries) {
        self.file = file.standardizedFileURL
        self.limit = max(1, limit)
    }

    public nonisolated func thumbnailURL(for id: UUID) -> URL {
        thumbnailsDirectory.appending(path: "\(id.uuidString).jpg")
    }

    // MARK: - Reading

    /// Loads persisted shared items newest-first. Returns `[]` when missing, unreadable,
    /// corrupt, or written by a newer schema version.
    public func load() -> [SharedItem] {
        switch readOutcomeWithOptionalLock() {
        case .loaded(let items):
            return Array(items.prefix(limit))
        case .missing:
            return []
        case .unsupportedNewerVersion(let version):
            LuttyLog.library.warning(
                "Shared list uses newer format version \(version, privacy: .public); leaving it untouched."
            )
            return []
        case .invalidFile, .corrupt:
            LuttyLog.library.warning("Shared list could not be read.")
            return []
        }
    }

    public func item(id: UUID) -> SharedItem? {
        load().first { $0.id == id }
    }

    /// Resolves every stored item against the live filesystem without mounting offline volumes.
    public func resolvedEntries() -> [ResolvedSharedItem] {
        let items = load()
        let thumbsDir = thumbnailsDirectory
        let origDir = originalsDirectory
        return items.map { Self.resolve($0, thumbnailsDirectory: thumbsDir, originalsDirectory: origDir) }
    }

    public nonisolated func resolve(_ item: SharedItem) -> ResolvedSharedItem {
        Self.resolve(item, thumbnailsDirectory: thumbnailsDirectory, originalsDirectory: originalsDirectory)
    }

    /// Resolves `item` for opening, checking file size first and then capture date when both are known.
    public nonisolated func resolveForOpen(_ item: SharedItem) async -> ResolvedSharedItem {
        await Self.resolveForOpen(item, thumbnailsDirectory: thumbnailsDirectory, originalsDirectory: originalsDirectory)
    }

    // MARK: - Mutating

    /// Records a newly shared item, deduplicating within 60 seconds for the same file, edit and destination
    /// while preserving all finished output paths. Keeps the newest `limit` entries and writes/removes
    /// thumbnails under the store lock.
    @discardableResult
    public func record(_ incoming: SharedItem, thumbnailJPEG: Data? = nil) throws -> SharedItem {
        var storedItem = incoming
        storedItem.edit = incoming.edit.withoutBookmark()
        let incomingOriginal = storedItem.normalizedOriginalPath
        let incomingEdit = storedItem.edit
        let incomingDest = storedItem.destinationID

        var chosenItem = storedItem
        _ = try performLockedMutation(thumbnailJPEG: thumbnailJPEG) { current in
            var updated = current

            if let incomingOriginal,
               let matchIndex = updated.firstIndex(where: { existing in
                   existing.normalizedOriginalPath == incomingOriginal
                       && existing.destinationID == incomingDest
                       && existing.edit.withoutBookmark() == incomingEdit
                       && abs(storedItem.date.timeIntervalSince(existing.date)) <= Self.dedupWindowSeconds
               }) {
                var merged = updated.remove(at: matchIndex)
                merged.date = storedItem.date
                if let bookmark = storedItem.originalBookmark { merged.originalBookmark = bookmark }
                if let size = storedItem.originalFileSize { merged.originalFileSize = size }
                if let captureDate = storedItem.captureDate { merged.captureDate = captureDate }
                if let name = storedItem.destinationName { merged.destinationName = name }
                if !storedItem.outputPaths.isEmpty {
                    var combined: [String] = []
                    var seen: Set<String> = []
                    for path in storedItem.outputPaths + merged.outputPaths {
                        let key = LibraryPathKey.normalizedFilePath(path)
                        if seen.insert(key).inserted {
                            combined.append(path)
                        }
                    }
                    merged.outputPaths = combined
                }
                merged.projectID = storedItem.projectID
                merged.projectPath = storedItem.projectPath
                if let copyName = storedItem.keptCopyFileName {
                    merged.keptCopyFileName = copyName
                    merged.keptCopySize = storedItem.keptCopySize
                }
                updated.insert(merged, at: 0)
                chosenItem = merged
            } else {
                updated.insert(storedItem, at: 0)
                chosenItem = storedItem
            }

            return (updated, [], chosenItem.id)
        }
        return chosenItem
    }

    /// Updates a stored entry's original path, bookmark, file size and capture date (e.g. after bookmark
    /// resolution or Relink).
    @discardableResult
    public func updateOriginal(id: UUID, url: URL) async throws -> SharedItem? {
        let standardized = url.standardizedFileURL
        let canonicalPath = LibraryPathKey.normalizedFilePath(standardized.path)
        let bookmark = Self.createBookmark(for: standardized)
        let metadata = try? await MediaMetadataReader.read(standardized, timeout: .seconds(2))
        let fileSize = metadata?.fileSize
            ?? (try? standardized.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        let captureDate = metadata?.captureDate ?? metadata?.fileCreationDate
        var updatedItem: SharedItem?
        _ = try performLockedMutation { current in
            var next = current
            if let index = next.firstIndex(where: { $0.id == id }) {
                next[index].originalPath = canonicalPath
                if let bookmark { next[index].originalBookmark = bookmark }
                if let fileSize { next[index].originalFileSize = fileSize }
                next[index].captureDate = captureDate
                updatedItem = next[index]
            }
            return (next, [], nil)
        }
        return updatedItem
    }

    /// Removes the item matching `id` and its thumbnail.
    @discardableResult
    public func remove(id: UUID) throws -> [SharedItem] {
        try performLockedMutation { current in
            var removed: [UUID] = []
            let remaining = current.filter { item in
                if item.id == id {
                    removed.append(item.id)
                    return false
                }
                return true
            }
            return (remaining, removed, nil)
        }
    }

    /// Clears all entries and removes their thumbnails and kept copies under the lock while leaving
    /// files from newer versions untouched.
    public func clear() throws {
        _ = try performLockedMutation(clearAllThumbnails: true, clearAllCopies: true) { current in
            ([], current.map(\.id), nil)
        }
    }

    /// Attaches a kept copy filename and size to an existing entry under the store lock.
    /// Verifies the copy file is still present on disk so a concurrent deletion cannot attach a missing file.
    /// If the entry was already removed and no other entry uses `fileName`, deletes the file under the lock.
    @discardableResult
    public func attachKeptCopy(entryID: UUID, fileName: String, size: Int64) throws -> Bool {
        var attached = false
        _ = try performLockedMutation { current in
            var next = current
            guard let copyURL = keptCopyURL(for: fileName) else {
                return (next, [], nil)
            }
            if let index = next.firstIndex(where: { $0.id == entryID }) {
                if let actualSize = Self.existingRegularFileSizeNonSymlink(at: copyURL),
                   actualSize > 0, actualSize == size {
                    next[index].keptCopyFileName = fileName
                    next[index].keptCopySize = actualSize
                    attached = true
                }
            } else if !next.contains(where: { $0.keptCopyFileName == fileName }) {
                removeKeptCopiesBestEffort(for: [fileName])
            }
            return (next, [], nil)
        }
        return attached
    }

    /// Removes the kept copy from the entry matching `id` while keeping the entry itself.
    /// Deletes the underlying file in `Originals/` under the lock if no other entry uses it.
    @discardableResult
    public func removeCopy(id: UUID) throws -> Bool {
        var hadCopy = false
        _ = try performLockedMutation { current in
            var next = current
            if let index = next.firstIndex(where: { $0.id == id }),
               next[index].keptCopyFileName != nil {
                next[index].keptCopyFileName = nil
                next[index].keptCopySize = nil
                hadCopy = true
            }
            return (next, [], nil)
        }
        return hadCopy
    }

    /// Removes all kept copies across every entry while keeping the entries themselves.
    /// Returns the number of entries that had a copy reference cleared.
    @discardableResult
    public func removeAllCopies() throws -> Int {
        var clearedCount = 0
        _ = try performLockedMutation(clearAllCopies: true) { current in
            var next = current
            for index in next.indices where next[index].keptCopyFileName != nil {
                next[index].keptCopyFileName = nil
                next[index].keptCopySize = nil
                clearedCount += 1
            }
            return (next, [], nil)
        }
        return clearedCount
    }

    // MARK: - Off-Main Capture & Recording

    /// Builds a `SharedItem` off the main actor (bookmark, file size, capture date, 320 px thumbnail)
    /// and saves it to `store`. Never throws or fails the caller's export.
    @discardableResult
    public static func recordShareOffMain(
        store: SharedHistoryStore = .shared,
        source: URL,
        outputs: [URL],
        edit: LibrarySnapshot.Edit,
        destinationID: String?,
        destinationName: String?,
        projectID: UUID? = nil,
        projectPath: String? = nil,
        date: Date = Date()
    ) async -> SharedItem? {
        let standardizedSource = source.standardizedFileURL
        let standardizedOutputs = outputs.map(\.standardizedFileURL)
        let isVideo = GradeEngine.isVideo(standardizedSource)
        let canonicalSource = LibraryPathKey.normalizedFilePath(standardizedSource.path)
        let canonicalOutputs = standardizedOutputs.map { LibraryPathKey.normalizedFilePath($0.path) }
        let canonicalProject = projectPath.map { LibraryPathKey.normalizedFolderPath($0) }

        let bookmark = createBookmark(for: standardizedSource)
        let metadata = try? await MediaMetadataReader.read(standardizedSource, timeout: .seconds(2))
        let fileSize = metadata?.fileSize
            ?? (try? standardizedSource.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        let captureDate = metadata?.captureDate ?? metadata?.fileCreationDate

        let thumbnailSource = standardizedOutputs.first(where: { isExistingRegularFile(at: $0) }) ?? standardizedSource
        let thumbnailJPEG = await makeThumbnailJPEG(from: thumbnailSource, maxLongEdge: thumbnailMaxLongEdge)

        let item = SharedItem(
            date: date,
            isVideo: isVideo,
            originalPath: canonicalSource,
            originalBookmark: bookmark,
            originalFileSize: fileSize,
            captureDate: captureDate,
            destinationID: destinationID,
            destinationName: destinationName,
            outputPaths: canonicalOutputs,
            projectID: projectID,
            projectPath: canonicalProject,
            edit: edit.withoutBookmark()
        )
        do {
            return try await store.record(item, thumbnailJPEG: thumbnailJPEG)
        } catch {
            LuttyLog.library.warning("Shared list could not be updated.")
            return nil
        }
    }

    /// Converts a `Grade` into `LibrarySnapshot.Edit` using explicit style tokens (for Camera Desk or CLI).
    public static func libraryEdit(
        from grade: Grade,
        lookToken: String? = nil,
        technicalToken: String? = nil
    ) -> LibrarySnapshot.Edit {
        let resolvedLook = lookToken ?? grade.look?.stockLook?.rawValue ?? grade.unresolvedCreativeStyle
        let resolvedTechnical = technicalToken ?? grade.technicalLook?.stockLook?.rawValue ?? grade.unresolvedTechnicalStyle
        return LibrarySnapshot.Edit(
            bookmark: nil,
            input: grade.input.rawValue,
            look: resolvedLook,
            lookLink: grade.lookLink,
            technical: resolvedTechnical,
            strength: grade.strength,
            crop: grade.crop.rawValue,
            rectangle: grade.cropRectangle,
            customCropRatio: grade.customCropRatio,
            cropVariants: grade.cropVariants.isEmpty ? nil : grade.cropVariants,
            geometry: grade.geometry.isIdentity ? nil : grade.geometry.normalized,
            auto: grade.autoMode.rawValue,
            autoBias: grade.autoBias,
            shotMatch: grade.shotMatch,
            picture: grade.picture,
            retouch: grade.retouch.isEmpty ? nil : grade.retouch,
            retouchOperations: grade.retouchOperations.isEmpty ? nil : grade.retouchOperations,
            styleLayers: grade.styleLayers,
            textOverlays: grade.textOverlays,
            timeline: grade.timeline,
            shotGrades: grade.shotGrades.isEmpty ? nil : grade.shotGrades,
            audio: grade.audio.isNeutral ? nil : grade.audio,
            rendering: grade.rendering == .standard ? nil : grade.rendering.rawValue,
            stabilisation: grade.stabilisation.isDefault ? nil : grade.stabilisation.clamped,
            clipMotion: grade.clipMotion.isNeutral ? nil : grade.clipMotion,
            videoFX: grade.videoFX.isEmpty ? nil : grade.videoFX,
            reelCover: grade.reelCover
        )
    }

    /// Generates an upright ~320 px JPEG thumbnail for a finished image or video file.
    /// Video frame extraction is bounded by a 2-second timeout so slow clips never stall completion.
    public static func makeThumbnailJPEG(from url: URL, maxLongEdge: Int = thumbnailMaxLongEdge) async -> Data? {
        guard isExistingRegularFile(at: url), maxLongEdge > 0 else { return nil }
        if GradeEngine.isVideo(url) {
            let cgImage: CGImage? = await withTimeout(.seconds(2)) {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: maxLongEdge, height: maxLongEdge)
                return try? await generator.image(at: .zero).image
            }
            guard let cgImage else { return nil }
            return encodeJPEG(cgImage, quality: 0.80)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxLongEdge,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return encodeJPEG(cgImage, quality: 0.80)
    }

    private static func withTimeout<T: Sendable>(
        _ duration: Duration,
        operation: @escaping @Sendable () async -> T?
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(for: duration)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private static func encodeJPEG(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, image, props as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    // MARK: - Resolution

    public static func resolve(
        _ item: SharedItem,
        thumbnailsDirectory: URL,
        originalsDirectory: URL? = nil
    ) -> ResolvedSharedItem {
        let resolvedOriginalsDir = originalsDirectory
            ?? thumbnailsDirectory.deletingLastPathComponent().appending(path: "Originals", directoryHint: .isDirectory)
        let outputKeys = Set(item.outputPaths.map { LibraryPathKey.normalizedFilePath($0) })

        func isUsableOriginal(_ candidate: URL) -> Bool {
            let standardized = candidate.standardizedFileURL
            guard !VolumeSpace.isUnmountedVolumePath(standardized) else { return false }
            guard isExistingRegularFile(at: standardized) else { return false }
            guard !isURL(standardized, insideDirectory: resolvedOriginalsDir) else { return false }
            let key = LibraryPathKey.normalizedFilePath(standardized.path)
            guard !outputKeys.contains(key) else { return false }
            return matchesRecordedSize(standardized, expected: item.originalFileSize)
        }

        var resolvedOriginal: URL?
        var isUnmounted = false

        if let rawPath = item.originalPath, !rawPath.isEmpty {
            let pathURL = URL(fileURLWithPath: rawPath).standardizedFileURL
            if isUsableOriginal(pathURL) {
                resolvedOriginal = pathURL
            } else if VolumeSpace.isUnmountedVolumePath(pathURL) {
                isUnmounted = true
            }
        }

        if resolvedOriginal == nil, let bookmark = item.originalBookmark,
           let bookmarkedURL = resolveBookmark(bookmark) {
            if isUsableOriginal(bookmarkedURL) {
                resolvedOriginal = bookmarkedURL
                isUnmounted = false
            } else if VolumeSpace.isUnmountedVolumePath(bookmarkedURL) {
                isUnmounted = true
            }
        }

        return makeResolvedItem(
            item: item,
            resolvedOriginal: resolvedOriginal,
            isUnmounted: isUnmounted,
            thumbnailsDirectory: thumbnailsDirectory,
            originalsDirectory: resolvedOriginalsDir
        )
    }

    /// Resolves `item` for opening: checks file size first and then capture date when both are known.
    /// If the file at the old path is not the original, falls through to the bookmark before reporting missing.
    public static func resolveForOpen(
        _ item: SharedItem,
        thumbnailsDirectory: URL,
        originalsDirectory: URL? = nil
    ) async -> ResolvedSharedItem {
        let resolvedOriginalsDir = originalsDirectory
            ?? thumbnailsDirectory.deletingLastPathComponent().appending(path: "Originals", directoryHint: .isDirectory)
        let outputKeys = Set(item.outputPaths.map { LibraryPathKey.normalizedFilePath($0) })

        func matchesOriginalIdentity(_ candidate: URL) async -> Bool {
            let standardized = candidate.standardizedFileURL
            guard !VolumeSpace.isUnmountedVolumePath(standardized) else { return false }
            guard isExistingRegularFile(at: standardized) else { return false }
            guard !isURL(standardized, insideDirectory: resolvedOriginalsDir) else { return false }
            let key = LibraryPathKey.normalizedFilePath(standardized.path)
            guard !outputKeys.contains(key) else { return false }
            guard matchesRecordedSize(standardized, expected: item.originalFileSize) else { return false }
            if let expectedDate = item.captureDate {
                let metadata = try? await MediaMetadataReader.read(standardized, timeout: .seconds(2))
                if let actualDate = metadata?.captureDate ?? metadata?.fileCreationDate {
                    guard abs(actualDate.timeIntervalSince(expectedDate)) <= 2.0 else { return false }
                }
            }
            return true
        }

        var resolvedOriginal: URL?
        var isUnmounted = false

        if let rawPath = item.originalPath, !rawPath.isEmpty {
            let pathURL = URL(fileURLWithPath: rawPath).standardizedFileURL
            if await matchesOriginalIdentity(pathURL) {
                resolvedOriginal = pathURL
            } else if VolumeSpace.isUnmountedVolumePath(pathURL) {
                isUnmounted = true
            }
        }

        if resolvedOriginal == nil, let bookmark = item.originalBookmark,
           let bookmarkedURL = resolveBookmark(bookmark) {
            if await matchesOriginalIdentity(bookmarkedURL) {
                resolvedOriginal = bookmarkedURL
                isUnmounted = false
            } else if VolumeSpace.isUnmountedVolumePath(bookmarkedURL) {
                isUnmounted = true
            }
        }

        return makeResolvedItem(
            item: item,
            resolvedOriginal: resolvedOriginal,
            isUnmounted: isUnmounted,
            thumbnailsDirectory: thumbnailsDirectory,
            originalsDirectory: resolvedOriginalsDir
        )
    }

    private static func matchesRecordedSize(_ url: URL, expected: Int64?) -> Bool {
        guard let expected else { return true }
        guard let actual = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) else {
            return false
        }
        return actual == expected
    }

    private static func makeResolvedItem(
        item: SharedItem,
        resolvedOriginal: URL?,
        isUnmounted: Bool,
        thumbnailsDirectory: URL,
        originalsDirectory: URL
    ) -> ResolvedSharedItem {
        let resolvedOutputs: [URL] = item.outputPaths.compactMap { rawPath in
            guard !rawPath.isEmpty else { return nil }
            let url = URL(fileURLWithPath: rawPath).standardizedFileURL
            guard !VolumeSpace.isUnmountedVolumePath(url), isExistingRegularFile(at: url) else { return nil }
            return url
        }

        var resolvedProject: URL?
        if let rawProject = item.projectPath, !rawProject.isEmpty {
            let projectURL = URL(fileURLWithPath: rawProject).standardizedFileURL
            if !VolumeSpace.isUnmountedVolumePath(projectURL), isExistingPackageDirectory(at: projectURL) {
                resolvedProject = projectURL
            }
        }

        let thumbCandidate = thumbnailsDirectory.appending(path: "\(item.id.uuidString).jpg")
        let thumbURL = existingRegularFileNonSymlink(at: thumbCandidate)

        var keptCopyURL: URL?
        var keptCopyBytes: Int64?
        if let fileName = item.keptCopyFileName,
           !fileName.isEmpty, fileName != ".", fileName != "..", !fileName.contains("/") {
            let candidate = originalsDirectory.appending(path: fileName)
            if let size = existingRegularFileSizeNonSymlink(at: candidate), size > 0 {
                keptCopyURL = candidate
                keptCopyBytes = size
            }
        }

        return ResolvedSharedItem(
            item: item,
            resolvedOriginalURL: resolvedOriginal,
            isOriginalUnmountedVolume: isUnmounted,
            resolvedOutputURLs: resolvedOutputs,
            resolvedProjectURL: resolvedProject,
            thumbnailURL: thumbURL,
            keptCopyURL: keptCopyURL,
            keptCopyBytes: keptCopyBytes
        )
    }

    /// True if `candidate` matches one of `item`'s finished exported files (never allowed as the original).
    public static func isFinishedCopy(_ candidate: URL, of item: SharedItem) -> Bool {
        let key = LibraryPathKey.normalizedFilePath(candidate.standardizedFileURL.path)
        return item.outputPaths.contains { LibraryPathKey.normalizedFilePath($0) == key }
    }

    public static func createBookmark(for url: URL) -> Data? {
        let standardized = url.standardizedFileURL
        guard !VolumeSpace.isUnmountedVolumePath(standardized),
              FileManager.default.fileExists(atPath: standardized.path) else {
            return nil
        }
        if let scoped = try? standardized.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            return scoped
        }
        return try? standardized.bookmarkData(
            options: [.minimalBookmark],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    public static func resolveBookmark(_ data: Data) -> URL? {
        var stale = false
        if let scoped = try? URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope, .withoutUI, .withoutMounting],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) {
            return scoped.standardizedFileURL
        }
        if let plain = try? URL(
            resolvingBookmarkData: data,
            options: [.withoutUI, .withoutMounting],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) {
            return plain.standardizedFileURL
        }
        return nil
    }

    private static func isExistingRegularFile(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    private static func isExistingPackageDirectory(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private static func existingRegularFileNonSymlink(at url: URL) -> URL? {
        guard let size = existingRegularFileSizeNonSymlink(at: url), size > 0 else { return nil }
        return url
    }

    private static func existingRegularFileSizeNonSymlink(at url: URL) -> Int64? {
        var info = Darwin.stat()
        let rc = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.lstat(path, &info)
        }
        guard rc == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        return Int64(info.st_size)
    }

    // MARK: - Thumbnail Files

    private func writeThumbnailBestEffort(_ data: Data, for id: UUID) {
        let dir = thumbnailsDirectory
        let target = thumbnailURL(for: id)
        do {
            try Self.validateNotSymlink(at: directory, expectDirectory: true)
            try Self.validateNotSymlink(at: dir, expectDirectory: true)
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try Self.writePrivateAtomicFile(data, to: target, in: dir)
        } catch {
            LuttyLog.library.warning("Shared list thumbnail could not be saved.")
        }
    }

    private func removeThumbnailsBestEffort(for ids: [UUID]) {
        guard !ids.isEmpty else { return }
        for id in ids {
            let url = thumbnailURL(for: id)
            url.withUnsafeFileSystemRepresentation { path in
                if let path { _ = Darwin.unlink(path) }
            }
        }
    }

    private func removeAllThumbnailsBestEffort() {
        let dir = thumbnailsDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil
        ) else { return }
        for url in files where url.pathExtension.lowercased() == "jpg" {
            let stem = url.deletingPathExtension().lastPathComponent
            if UUID(uuidString: stem) != nil {
                url.withUnsafeFileSystemRepresentation { path in
                    if let path { _ = Darwin.unlink(path) }
                }
            }
        }
    }

    private func removeKeptCopiesBestEffort(for fileNames: Set<String>) {
        guard !fileNames.isEmpty else { return }
        for fileName in fileNames {
            guard let url = keptCopyURL(for: fileName) else { continue }
            url.withUnsafeFileSystemRepresentation { path in
                if let path { _ = Darwin.unlink(path) }
            }
        }
    }

    private func removeAllKeptCopiesBestEffort() {
        let dir = originalsDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil
        ) else { return }
        let copyWorkerActive = isCopyLockHeld()
        for url in files {
            let name = url.lastPathComponent
            // Keep the copy serialisation lock file intact, and never unlink an active worker's temp file.
            guard name != ".copy.lock" else { continue }
            if copyWorkerActive, name.hasPrefix(".shared-copy-") && name.hasSuffix(".tmp") {
                continue
            }
            url.withUnsafeFileSystemRepresentation { path in
                if let path { _ = Darwin.unlink(path) }
            }
        }
    }

    private func isCopyLockHeld() -> Bool {
        let copyLock = originalsDirectory.appending(path: ".copy.lock")
        let fd = copyLock.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.open(path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { return false }
        defer { _ = Darwin.close(fd) }
        if Darwin.flock(fd, LOCK_EX | LOCK_NB) == 0 {
            return false
        }
        return errno == EWOULDBLOCK
    }

    // MARK: - Hardened Atomic I/O

    private func performLockedMutation(
        thumbnailJPEG: Data? = nil,
        clearAllThumbnails: Bool = false,
        clearAllCopies: Bool = false,
        _ transform: ([SharedItem]) -> (next: [SharedItem], removedIDs: [UUID], thumbnailID: UUID?)
    ) throws -> [SharedItem] {
        try Self.validateNotSymlink(at: directory, expectDirectory: true)
        try Self.validateNotSymlink(at: file, expectDirectory: false)

        let lockResult: Result<[SharedItem], Error>
        do {
            lockResult = try POSIXFileLock.withExclusiveLock(at: lockFile, timeout: .seconds(5)) {
                Result {
                    let current: [SharedItem]
                    switch Self.readOutcome(from: file) {
                    case .missing:
                        current = []
                    case .loaded(let items):
                        current = items
                    case .corrupt:
                        // Keep the damaged file aside so no data is lost, then start clean.
                        Self.moveDamagedFileAside(file)
                        current = []
                    case .unsupportedNewerVersion(let version):
                        throw LuttyError.message(
                            "The shared list (version \(version)) was written by a newer version of Lutty."
                        )
                    case .invalidFile(let reason):
                        throw LuttyError.message(reason)
                    }

                    let outcome = transform(current)
                    var next = outcome.next
                    var removedIDs = outcome.removedIDs
                    if next.count > limit {
                        removedIDs.append(contentsOf: next[limit...].map(\.id))
                        next = Array(next.prefix(limit))
                    }
                    try writeDocument(sent: next)
                    if clearAllThumbnails {
                        removeAllThumbnailsBestEffort()
                    } else {
                        removeThumbnailsBestEffort(for: removedIDs)
                    }
                    let previousCopies = Set(current.compactMap(\.keptCopyFileName))
                    let liveCopies = Set(next.compactMap(\.keptCopyFileName))
                    if clearAllCopies {
                        removeAllKeptCopiesBestEffort()
                    } else {
                        let unreferenced = previousCopies.subtracting(liveCopies)
                        removeKeptCopiesBestEffort(for: unreferenced)
                    }
                    if let thumbnailJPEG, !thumbnailJPEG.isEmpty,
                       let thumbID = outcome.thumbnailID,
                       next.contains(where: { $0.id == thumbID }) {
                        writeThumbnailBestEffort(thumbnailJPEG, for: thumbID)
                    }
                    return next
                }
            }
        } catch let error as POSIXError {
            throw LuttyError.message("Could not lock shared list: \(error.localizedDescription)")
        }

        return try lockResult.get()
    }

    private func readOutcomeWithOptionalLock() -> DiskReadOutcome {
        guard let dirStat = FileStatIdentity.stat(at: directory),
              (dirStat.mode & S_IFMT) == S_IFDIR,
              FileStatIdentity.stat(at: file) != nil || FileStatIdentity.stat(at: lockFile) != nil else {
            return Self.readOutcome(from: file)
        }
        do {
            return try POSIXFileLock.withExclusiveLock(
                at: lockFile,
                createParentDirectory: false,
                timeout: .seconds(5)
            ) {
                Self.readOutcome(from: file)
            }
        } catch {
            return Self.readOutcome(from: file)
        }
    }

    private func writeDocument(sent: [SharedItem]) throws {
        try Self.validateNotSymlink(at: directory, expectDirectory: true)
        try Self.validateNotSymlink(at: file, expectDirectory: false)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = Self.makeEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let document = DiskDocument(version: Self.currentVersion, sent: sent)
        var data = try encoder.encode(document)
        data.append(0x0A)
        guard data.count <= Self.maximumFileBytes else {
            throw LuttyError.message("The shared list exceeds the size limit.")
        }
        try Self.writePrivateAtomicFile(data, to: file, in: directory)
    }

    private static func moveDamagedFileAside(_ file: URL) {
        let base = file.deletingPathExtension()
        let aside = base.appendingPathExtension("unreadable-\(UUID().uuidString.prefix(8)).json")
        try? FileManager.default.moveItem(at: file, to: aside)
    }

    private static func readOutcome(from url: URL) -> DiskReadOutcome {
        do {
            try validateNotSymlink(at: url.deletingLastPathComponent(), expectDirectory: true)
            try validateNotSymlink(at: url, expectDirectory: false)
        } catch {
            return .invalidFile(error.localizedDescription)
        }

        let data: Data
        do {
            guard let readData = try readRegularFileNoFollow(url, limit: maximumFileBytes) else {
                return .missing
            }
            data = readData
        } catch let error as LuttyError {
            return .invalidFile(error.localizedDescription)
        } catch {
            return .corrupt(error.localizedDescription)
        }

        guard !data.isEmpty else {
            return .corrupt("Shared list file is empty.")
        }

        let document: DiskDocument
        do {
            document = try makeDecoder().decode(DiskDocument.self, from: data)
        } catch {
            return .corrupt("Invalid shared list JSON.")
        }

        if document.version > currentVersion {
            return .unsupportedNewerVersion(document.version)
        }
        guard document.version >= 1 else {
            return .corrupt("Unsupported shared list version.")
        }

        return .loaded(document.sent)
    }

    private static func readRegularFileNoFollow(_ url: URL, limit: Int) throws -> Data? {
        // Must succeed even inside a cancelled task so cancellation never looks like a damaged file.
        let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        if descriptor < 0 {
            let code = errno
            if code == ENOENT { return nil }
            if code == ELOOP {
                throw LuttyError.message("Refusing to follow symbolic link for shared list.")
            }
            throw LuttyError.message("Could not open shared list file.")
        }
        defer { _ = Darwin.close(descriptor) }

        var info = Darwin.stat()
        guard Darwin.fstat(descriptor, &info) == 0 else {
            throw LuttyError.message("Could not inspect shared list file.")
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw LuttyError.message("Expected a regular file for the shared list.")
        }
        guard info.st_size <= limit else {
            throw LuttyError.message("The shared list exceeds the size limit.")
        }

        var data = Data()
        if info.st_size > 0 {
            data.reserveCapacity(Int(info.st_size))
        }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count <= limit {
            let requested = min(limit + 1 - data.count, buffer.count)
            let count = Darwin.read(descriptor, &buffer, requested)
            if count == 0 { return data }
            if count < 0 {
                if errno == EINTR { continue }
                throw LuttyError.message("Could not read shared list file.")
            }
            data.append(contentsOf: buffer.prefix(count))
        }
        throw LuttyError.message("The shared list exceeds the size limit.")
    }

    private static func validateNotSymlink(at url: URL, expectDirectory: Bool) throws {
        var st = Darwin.stat()
        let rc = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.lstat(path, &st)
        }
        if rc != 0 {
            if errno == ENOENT { return }
            throw LuttyError.message("Could not inspect shared list location.")
        }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            throw LuttyError.message("Refusing to follow symbolic link in shared list.")
        }
        if expectDirectory {
            guard fileType == S_IFDIR else {
                throw LuttyError.message("Expected a directory for the shared list.")
            }
        } else {
            guard fileType == S_IFREG else {
                throw LuttyError.message("Expected a regular file for the shared list.")
            }
        }
    }

    private static func writePrivateAtomicFile(_ data: Data, to destination: URL, in directory: URL) throws {
        let tempURL = directory.appending(path: ".shared-\(UUID().uuidString).tmp")
        let fd = tempURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        guard fd >= 0 else {
            throw LuttyError.message("Could not create temporary shared list file.")
        }
        var closed = false
        var published = false
        defer {
            if !closed { _ = Darwin.close(fd) }
            if !published {
                tempURL.withUnsafeFileSystemRepresentation { path in
                    if let path { _ = Darwin.unlink(path) }
                }
            }
        }
        if Darwin.fchmod(fd, 0o600) != 0 {
            throw LuttyError.message("Could not set permissions on shared list file.")
        }
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw LuttyError.message("Could not write shared list file.")
                }
                written += count
            }
        }
        if Darwin.fsync(fd) != 0 {
            let code = errno
            if code != EINVAL && code != ENOTSUP {
                throw LuttyError.message("Could not flush shared list file.")
            }
        }
        if Darwin.close(fd) != 0 {
            closed = true
            throw LuttyError.message("Could not close shared list file.")
        }
        closed = true
        try validateNotSymlink(at: destination, expectDirectory: false)
        let renamed = tempURL.withUnsafeFileSystemRepresentation { src in
            destination.withUnsafeFileSystemRepresentation { dst -> Int32 in
                guard let src, let dst else { errno = EINVAL; return -1 }
                return Darwin.rename(src, dst)
            }
        }
        if renamed != 0 {
            throw LuttyError.message("Could not publish shared list file.")
        }
        published = true
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
