import AVFoundation
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import LuttyCore
import LuttyFoundation
import LuttyUnify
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
    public var originalModifiedSeconds: Int?
    public var originalModifiedNanoseconds: Int?
    /// The file's number on its disk. It finds an original that was moved after another file took its old place.
    public var originalFileNumber: UInt64?
    public var captureDate: Date?
    public var destinationID: String?
    public var destinationName: String?
    public var outputPaths: [String]
    public var projectID: UUID?
    public var projectPath: String?
    /// The virtual copy that was shared, when it wasn't the file itself. The edit belongs to that copy.
    public var virtualCopyID: UUID?
    public var virtualCopyName: String?
    /// Filename of the kept original inside `Originals/` beside `shared.json`, if one was saved.
    public var keptCopyFileName: String?
    /// Recorded byte size of the kept copy when stored.
    public var keptCopySize: Int64?
    /// True when the background drainer should still make or attach a kept copy for this entry.
    public var pendingCopy: Bool
    public var edit: LibrarySnapshot.Edit
    public var clipSequence: ClipSequence?
    public var reel: ProjectUnifyState?
    public var moments: ClipMoments?
    /// Project identities are independent of the receipt IDs used by the copy worker.
    public var mediaID: UUID?
    public var sourceForID: UUID?
    public var additionalSources: [SharedItem] = []
    public var sources: [SharedItem] { [self] + additionalSources }
    public var needsCopies: Bool { pendingCopy || additionalSources.contains(where: \.pendingCopy) }

    fileprivate mutating func discardCopies() {
        keptCopyFileName = nil
        keptCopySize = nil
        pendingCopy = false
        for index in additionalSources.indices { additionalSources[index].discardCopies() }
    }

    public init(
        id: UUID = UUID(),
        date: Date = Date(),
        isVideo: Bool,
        originalPath: String? = nil,
        originalBookmark: Data? = nil,
        originalFileSize: Int64? = nil,
        originalModifiedSeconds: Int? = nil,
        originalModifiedNanoseconds: Int? = nil,
        originalFileNumber: UInt64? = nil,
        captureDate: Date? = nil,
        destinationID: String? = nil,
        destinationName: String? = nil,
        outputPaths: [String] = [],
        projectID: UUID? = nil,
        projectPath: String? = nil,
        virtualCopyID: UUID? = nil,
        virtualCopyName: String? = nil,
        keptCopyFileName: String? = nil,
        keptCopySize: Int64? = nil,
        pendingCopy: Bool = false,
        edit: LibrarySnapshot.Edit = LibrarySnapshot.Edit(),
        clipSequence: ClipSequence? = nil
    ) {
        self.id = id
        self.date = date
        self.isVideo = isVideo
        self.originalPath = originalPath
        self.originalBookmark = originalBookmark
        self.originalFileSize = originalFileSize
        self.originalModifiedSeconds = originalModifiedSeconds
        self.originalModifiedNanoseconds = originalModifiedNanoseconds
        self.originalFileNumber = originalFileNumber
        self.captureDate = captureDate
        self.destinationID = destinationID
        self.destinationName = destinationName
        self.outputPaths = outputPaths
        self.projectID = projectID
        self.projectPath = projectPath
        self.virtualCopyID = virtualCopyID
        self.virtualCopyName = virtualCopyName
        self.keptCopyFileName = keptCopyFileName
        self.keptCopySize = keptCopySize
        self.pendingCopy = pendingCopy
        self.edit = edit.withoutBookmark()
        self.clipSequence = clipSequence
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case date
        case isVideo
        case originalPath
        case originalBookmark
        case originalFileSize
        case originalModifiedSeconds
        case originalModifiedNanoseconds
        case originalFileNumber
        case captureDate
        case destinationID
        case destinationName
        case outputPaths
        case projectID
        case projectPath
        case virtualCopyID
        case virtualCopyName
        case keptCopyFileName
        case keptCopySize
        case pendingCopy
        case edit
        case clipSequence, reel, moments, additionalSources, mediaID, sourceForID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        date = try container.decode(Date.self, forKey: .date)
        isVideo = try container.decode(Bool.self, forKey: .isVideo)
        originalPath = try container.decodeIfPresent(String.self, forKey: .originalPath)
        originalBookmark = try container.decodeIfPresent(Data.self, forKey: .originalBookmark)
        originalFileSize = try container.decodeIfPresent(Int64.self, forKey: .originalFileSize)
        originalModifiedSeconds = try container.decodeIfPresent(Int.self, forKey: .originalModifiedSeconds)
        originalModifiedNanoseconds = try container.decodeIfPresent(Int.self, forKey: .originalModifiedNanoseconds)
        originalFileNumber = try container.decodeIfPresent(UInt64.self, forKey: .originalFileNumber)
        captureDate = try container.decodeIfPresent(Date.self, forKey: .captureDate)
        destinationID = try container.decodeIfPresent(String.self, forKey: .destinationID)
        destinationName = try container.decodeIfPresent(String.self, forKey: .destinationName)
        outputPaths = try container.decodeIfPresent([String].self, forKey: .outputPaths) ?? []
        projectID = try container.decodeIfPresent(UUID.self, forKey: .projectID)
        projectPath = try container.decodeIfPresent(String.self, forKey: .projectPath)
        virtualCopyID = try container.decodeIfPresent(UUID.self, forKey: .virtualCopyID)
        virtualCopyName = try container.decodeIfPresent(String.self, forKey: .virtualCopyName)
        keptCopyFileName = try container.decodeIfPresent(String.self, forKey: .keptCopyFileName)
        keptCopySize = try container.decodeIfPresent(Int64.self, forKey: .keptCopySize)
        pendingCopy = try container.decodeIfPresent(Bool.self, forKey: .pendingCopy) ?? false
        edit = (try container.decodeIfPresent(LibrarySnapshot.Edit.self, forKey: .edit) ?? LibrarySnapshot.Edit()).withoutBookmark()
        reel = try container.decodeIfPresent(ProjectUnifyState.self, forKey: .reel)
        moments = try container.decodeIfPresent(ClipMoments.self, forKey: .moments)
        mediaID = try container.decodeIfPresent(UUID.self, forKey: .mediaID)
        sourceForID = try container.decodeIfPresent(UUID.self, forKey: .sourceForID)
        additionalSources = try container.decodeIfPresent([SharedItem].self, forKey: .additionalSources) ?? []
        clipSequence = try container.decodeIfPresent(ClipSequence.self, forKey: .clipSequence)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(date, forKey: .date)
        try container.encode(isVideo, forKey: .isVideo)
        try container.encodeIfPresent(originalPath, forKey: .originalPath)
        try container.encodeIfPresent(originalBookmark, forKey: .originalBookmark)
        try container.encodeIfPresent(originalFileSize, forKey: .originalFileSize)
        try container.encodeIfPresent(originalModifiedSeconds, forKey: .originalModifiedSeconds)
        try container.encodeIfPresent(originalModifiedNanoseconds, forKey: .originalModifiedNanoseconds)
        try container.encodeIfPresent(originalFileNumber, forKey: .originalFileNumber)
        try container.encodeIfPresent(captureDate, forKey: .captureDate)
        try container.encodeIfPresent(destinationID, forKey: .destinationID)
        try container.encodeIfPresent(destinationName, forKey: .destinationName)
        if !outputPaths.isEmpty {
            try container.encode(outputPaths, forKey: .outputPaths)
        }
        try container.encodeIfPresent(projectID, forKey: .projectID)
        try container.encodeIfPresent(projectPath, forKey: .projectPath)
        try container.encodeIfPresent(virtualCopyID, forKey: .virtualCopyID)
        try container.encodeIfPresent(virtualCopyName, forKey: .virtualCopyName)
        try container.encodeIfPresent(keptCopyFileName, forKey: .keptCopyFileName)
        try container.encodeIfPresent(keptCopySize, forKey: .keptCopySize)
        if pendingCopy {
            try container.encode(true, forKey: .pendingCopy)
        }
        try container.encode(edit.withoutBookmark(), forKey: .edit)
        try container.encodeIfPresent(reel, forKey: .reel)
        try container.encodeIfPresent(moments, forKey: .moments)
        try container.encodeIfPresent(mediaID, forKey: .mediaID)
        try container.encodeIfPresent(sourceForID, forKey: .sourceForID)
        if !additionalSources.isEmpty { try container.encode(additionalSources, forKey: .additionalSources) }
        try container.encodeIfPresent(clipSequence, forKey: .clipSequence)
    }

    /// Use the resolved film even when the retained original was restored under a new name.
    public func projectViewState(for film: URL, selectedMediaID: UUID? = nil) -> ProjectViewState {
        var state = ProjectViewState(lastPage: "looks", selectedMediaID: selectedMediaID)
        if reel != nil { state.lastPage = "unify" }
        guard clipSequence != nil else { return state }
        state.lastPage = "media"
        state.unknownFields["clipsFilmPath"] = .string(CanonicalPath.standardized(film.path))
        state.unknownFields["clipsOpen"] = .bool(true)
        if let destinationID { state.unknownFields["clipsPresetID"] = .string(destinationID) }
        return state
    }

    /// Plain display name for lists and alerts.
    public var displayName: String {
        if reel != nil, let output = outputPaths.first { return URL(fileURLWithPath: output).lastPathComponent }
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

    /// Filled for delivery summaries. Individual source resolution stays independent for relink and deletion.
    public var additionalResolvedSources: [ResolvedSharedItem] = []
    public var isOriginalAvailable: Bool { resolvedOriginalURL != nil && additionalResolvedSources.allSatisfy(\.isOriginalAvailable) }
    public var hasKeptCopy: Bool { keptCopyURL != nil || additionalResolvedSources.contains(where: \.hasKeptCopy) }
    public var canOpen: Bool {
        (resolvedOriginalURL != nil || keptCopyURL != nil) && additionalResolvedSources.allSatisfy(\.canOpen)
    }
    /// Whether the project this was shared from is still there, or on a disk that isn't connected. It may list the file at
    /// `originalPath`, which is what lets it relink the file. So only opening that project may change `originalPath`.
    public var projectMayListOldPlace: Bool {
        if resolvedProjectURL != nil { return true }
        guard let path = item.projectPath, !path.isEmpty else { return false }
        return VolumeSpace.isUnmountedVolumePath(URL(fileURLWithPath: path))
    }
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

private extension Array where Element == SharedItem {
    var copyNames: Set<String> { Set(flatMap(\.sources).compactMap(\.keptCopyFileName)) }

    func pendingSource(_ id: UUID) -> WritableKeyPath<Self, SharedItem>? {
        for i in indices {
            if self[i].id == id, self[i].pendingCopy { return \Self.[i] }
            if let j = self[i].additionalSources.firstIndex(where: { $0.id == id && $0.pendingCopy }) {
                return \Self.[i].additionalSources[j]
            }
        }
        return nil
    }
}

/// App-global persistence store for the Shared list (`shared.json`), shared between Lutty and `lutty-cli`.
///
/// Uses `LUTTY_STATE_DIR` when set (which tests and CLI scenarios use), `0o700` directory creation,
/// `0o600` temp-file staging with `fsync` + atomic `rename`, `O_NOFOLLOW` symlink rejection,
/// cross-process `POSIXFileLock`, and damaged-file recovery that sets corrupt files aside while
/// leaving files written by newer Lutty versions untouched. Never writes file paths to logs.
public actor SharedHistoryStore {
    /// How many of the newest entries are always kept. Older ones stay only while their kept copy is the last original.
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

    /// Accepts only generated copy filenames: `<UUID>` or `<UUID>.<alphanumeric>`.
    public static func isValidGeneratedCopyName(_ fileName: String) -> Bool {
        guard !fileName.isEmpty, !fileName.contains("/") else { return false }
        let parts = fileName.split(separator: ".", omittingEmptySubsequences: false)
        switch parts.count {
        case 1:
            let stem = String(parts[0])
            return stem.count == 36 && UUID(uuidString: stem) != nil
        case 2:
            let stem = String(parts[0])
            let ext = parts[1]
            return stem.count == 36
                && UUID(uuidString: stem) != nil
                && !ext.isEmpty
                && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        default:
            return false
        }
    }

    public nonisolated func keptCopyURL(for fileName: String) -> URL? {
        guard Self.isValidGeneratedCopyName(fileName) else {
            return nil
        }
        return originalsDirectory.appending(path: fileName)
    }

    public nonisolated func isInsideOriginalsDirectory(_ url: URL) -> Bool {
        Self.isURL(url, insideDirectory: originalsDirectory)
    }

    private static func isURL(_ url: URL, insideDirectory directory: URL) -> Bool {
        let resolvedFile = LibraryPathKey.normalizedFilePath(
            url.mediaFile.resolvingSymlinksInPath().standardizedFileURL.path
        )
        let resolvedDir = LibraryPathKey.normalizedFolderPath(
            directory.resolvingSymlinksInPath().standardizedFileURL.path
        )
        return resolvedFile.hasPrefix(resolvedDir + "/")
    }

    /// Total bytes across all valid generated-name copies in `Originals/` on disk (including any
    /// unreferenced copies preserved after a damaged `shared.json` was set aside). Returns `0` if
    /// `Originals/` does not exist or is a symlink.
    public func totalCopiesBytes() -> Int64 {
        Self.totalCopiesBytes(in: originalsDirectory, parentDirectory: directory)
    }

    public static func totalCopiesBytes(in originalsDirectory: URL, parentDirectory: URL? = nil) -> Int64 {
        copyFiles(in: originalsDirectory, parentDirectory: parentDirectory).values.reduce(0, +)
    }

    /// The size of every generated-name copy in `originalsDirectory`, by name.
    private static func copyFiles(in originalsDirectory: URL, parentDirectory: URL? = nil) -> [String: Int64] {
        let parent = parentDirectory ?? originalsDirectory.deletingLastPathComponent()
        guard (try? validateNotSymlink(at: parent, expectDirectory: true)) != nil,
              (try? validateNotSymlink(at: originalsDirectory, expectDirectory: true)) != nil,
              let files = try? FileManager.default.contentsOfDirectory(
                  at: originalsDirectory,
                  includingPropertiesForKeys: nil
              ) else {
            return [:]
        }
        var sizes: [String: Int64] = [:]
        for url in files {
            let name = url.lastPathComponent
            guard isValidGeneratedCopyName(name),
                  let size = existingRegularFileSizeNonSymlink(at: url),
                  size > 0 else { continue }
            sizes[name] = size
        }
        return sizes
    }

    /// Whether `Originals/` holds copies that no entry uses, such as those kept after a damaged list was set aside.
    /// They may be the only originals left, and Clear List and Remove All Copies delete them too.
    public func hasUnlistedCopies() -> Bool {
        let listed = load().copyNames
        return Self.copyFiles(in: originalsDirectory, parentDirectory: directory).keys.contains { !listed.contains($0) }
    }

    /// The kept copies that are the last original and would be deleted if the entry `id`, or every entry, left the list.
    /// Each copy is returned once, with one of its entries. An original on a disk that isn't connected counts as gone.
    public nonisolated func lastOriginals(removing id: UUID? = nil) async -> [ResolvedSharedItem] {
        let deliveries = await load()
        let removingIDs = Set(deliveries.filter { $0.id == id }.flatMap(\.sources).map(\.id))
        let entriesByCopy = Dictionary(grouping: deliveries.flatMap(\.sources).filter { $0.keptCopyFileName != nil }) {
            $0.keptCopyFileName ?? ""
        }
        var found: [ResolvedSharedItem] = []
        for entries in entriesByCopy.values {
            // Another entry keeps the copy.
            if id != nil, entries.contains(where: { !removingIDs.contains($0.id) }) { continue }
            var last: ResolvedSharedItem?
            for entry in entries {
                let resolved = await resolveForOpen(entry)
                if resolved.isOriginalAvailable {
                    last = nil
                    break
                }
                if resolved.hasKeptCopy { last = resolved }
            }
            if let last { found.append(last) }
        }
        return found
    }

    /// Total bytes across unique kept copies referenced by `entries` (shared copies are counted once).
    public static func totalCopiesBytes(in entries: [ResolvedSharedItem]) -> Int64 {
        var seen: Set<String> = []
        var total: Int64 = 0
        for entry in entries.flatMap({ [$0] + $0.additionalResolvedSources }) {
            guard let name = entry.item.keptCopyFileName,
                  isValidGeneratedCopyName(name),
                  let bytes = entry.keptCopyBytes,
                  seen.insert(name).inserted else { continue }
            total += bytes
        }
        return total
    }

    public func hasPendingCopies() -> Bool {
        load().contains(where: \.needsCopies)
    }

    package enum CopyCleanupState: Sendable {
        case healthy(referencedCopies: Set<String>)
        case preserveUnreferenced
    }

    /// Reads the list under its lock to decide whether unreferenced files in `Originals/` may be pruned.
    /// If `shared.json` is unreadable/newer-version or a damaged file has been set aside, preserves
    /// unreferenced copies because they may be the only originals left.
    package func readCopyCleanupState() -> CopyCleanupState {
        // Read first. A damaged list is set aside before a new one is written, so whoever reads the new one finds it.
        let outcome = readOutcomeWithOptionalLock()
        if hasDamagedFileAside() {
            return .preserveUnreferenced
        }
        switch outcome {
        case .loaded(let items):
            return .healthy(referencedCopies: items.copyNames)
        case .missing:
            return .healthy(referencedCopies: [])
        case .corrupt, .unsupportedNewerVersion, .invalidFile:
            return .preserveUnreferenced
        }
    }

    private nonisolated func hasDamagedFileAside() -> Bool {
        let stemPrefix = "\(file.deletingPathExtension().lastPathComponent).unreadable-"
        // When nobody can tell, the copies stay.
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return true
        }
        return names.contains { $0.hasPrefix(stemPrefix) && $0.hasSuffix(".json") }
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
            return items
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
        return items.map { item in
            var summary = Self.resolve(item, thumbnailsDirectory: thumbsDir, originalsDirectory: origDir)
            summary.additionalResolvedSources = item.additionalSources.map {
                Self.resolve($0, thumbnailsDirectory: thumbsDir, originalsDirectory: origDir)
            }
            return summary
        }
    }

    public nonisolated func resolve(_ item: SharedItem) -> ResolvedSharedItem {
        Self.resolve(item, thumbnailsDirectory: thumbnailsDirectory, originalsDirectory: originalsDirectory)
    }

    /// Resolves `item` for opening, checking file size first and then capture date when both are known.
    public nonisolated func resolveForOpen(_ item: SharedItem) async -> ResolvedSharedItem {
        await Self.resolveForOpen(item, thumbnailsDirectory: thumbnailsDirectory, originalsDirectory: originalsDirectory)
    }

    // MARK: - Mutating

    /// Records a newly shared item, deduplicating within 60 seconds for the same file, edit, destination
    /// and clip sequence while preserving all finished output paths. A file that has changed since is another original, so it gets its own
    /// entry and copy. Keeps the newest `limit` entries, and any older one whose kept copy may be the only original left.
    /// Writes/removes thumbnails under the store lock.
    @discardableResult
    public func record(_ incoming: SharedItem, thumbnailJPEG: Data? = nil) throws -> SharedItem {
        var storedItem = incoming
        storedItem.edit = incoming.edit.withoutBookmark()
        let incomingOriginal = storedItem.normalizedOriginalPath
        let incomingEdit = storedItem.edit
        let incomingDest = storedItem.destinationID
        let incomingClipSequence = storedItem.clipSequence

        var chosenItem = storedItem
        let droppable = entriesToDropAtLimit()
        _ = try performLockedMutation(thumbnailJPEG: thumbnailJPEG, droppable: droppable) { current in
            var updated = current

            if let incomingOriginal,
               let matchIndex = updated.firstIndex(where: { existing in
                   existing.normalizedOriginalPath == incomingOriginal
                       && existing.destinationID == incomingDest
                       && existing.virtualCopyID == storedItem.virtualCopyID
                       && existing.edit.withoutBookmark() == incomingEdit
                       && existing.reel == nil && storedItem.reel == nil
                       && existing.additionalSources.isEmpty && storedItem.additionalSources.isEmpty
                       && existing.moments == storedItem.moments
                       && existing.clipSequence == incomingClipSequence
                       && Self.isSameVersion(existing, storedItem)
                       && abs(storedItem.date.timeIntervalSince(existing.date)) <= Self.dedupWindowSeconds
               }) {
                var merged = updated.remove(at: matchIndex)
                merged.date = storedItem.date
                if let bookmark = storedItem.originalBookmark { merged.originalBookmark = bookmark }
                if let size = storedItem.originalFileSize { merged.originalFileSize = size }
                if let mtimeSec = storedItem.originalModifiedSeconds { merged.originalModifiedSeconds = mtimeSec }
                if let mtimeNsec = storedItem.originalModifiedNanoseconds { merged.originalModifiedNanoseconds = mtimeNsec }
                if let number = storedItem.originalFileNumber { merged.originalFileNumber = number }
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
                    merged.pendingCopy = storedItem.pendingCopy
                } else if storedItem.pendingCopy {
                    let hasValidCopy: Bool = {
                        guard let name = merged.keptCopyFileName,
                              (try? Self.validateNotSymlink(at: originalsDirectory, expectDirectory: true)) != nil,
                              let copyURL = keptCopyURL(for: name),
                              let copyBytes = Self.existingRegularFileSizeNonSymlink(at: copyURL),
                              copyBytes > 0 else { return false }
                        return true
                    }()
                    if !hasValidCopy {
                        merged.pendingCopy = true
                    }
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

    /// Whether two entries for one path are of the same file. What wasn't recorded can't tell them apart.
    private static func isSameVersion(_ one: SharedItem, _ other: SharedItem) -> Bool {
        func agree<T: Equatable>(_ a: T?, _ b: T?) -> Bool { a == nil || b == nil || a == b }
        return agree(one.originalFileSize, other.originalFileSize)
            && agree(one.originalModifiedSeconds, other.originalModifiedSeconds)
            && agree(one.originalModifiedNanoseconds, other.originalModifiedNanoseconds)
    }

    /// The entries over the limit that can go although they have a kept copy, because the original is certainly still
    /// there or the copy isn't. Looking at files takes a moment, so this comes before the list is locked.
    private func entriesToDropAtLimit() -> Set<UUID> {
        let over = load().dropFirst(limit - 1).filter { !$0.sources.compactMap(\.keptCopyFileName).isEmpty }
        return Set(over.filter { delivery in
            delivery.sources.allSatisfy { item in
                let resolved = Self.resolve(item, thumbnailsDirectory: thumbnailsDirectory,
                                            originalsDirectory: originalsDirectory, requiresSameTime: true)
                return resolved.isOriginalAvailable || !resolved.hasKeptCopy
            }
        }.map(\.id))
    }

    /// Updates a stored entry's original path, bookmark, file identity and capture date (e.g. after bookmark
    /// resolution, restore from kept copy, or Relink). Preserves an existing `captureDate` when the new one is nil.
    @discardableResult
    public func updateOriginal(id: UUID, url: URL) async throws -> SharedItem? {
        let standardized = url.mediaFile.standardizedFileURL
        let canonicalPath = LibraryPathKey.normalizedFilePath(standardized.path)
        let bookmark = Self.createBookmark(for: standardized)
        let statInfo = Self.regularFileStat(at: standardized)
        let metadata = try? await MediaMetadataReader.read(standardized, timeout: .seconds(2))
        let fileSize = statInfo?.size ?? metadata?.fileSize
        let captureDate = metadata?.captureDate ?? metadata?.fileCreationDate
        var updatedItem: SharedItem?
        _ = try performLockedMutation { current in
            var next = current
            if let index = next.firstIndex(where: { $0.id == id }) {
                next[index].originalPath = canonicalPath
                next[index].clipSequence?.path = canonicalPath
                if let bookmark { next[index].originalBookmark = bookmark }
                if let fileSize { next[index].originalFileSize = fileSize }
                if let statInfo {
                    next[index].originalModifiedSeconds = statInfo.mtimeSeconds
                    next[index].originalModifiedNanoseconds = statInfo.mtimeNanoseconds
                    next[index].originalFileNumber = statInfo.inode
                }
                if let captureDate { next[index].captureDate = captureDate }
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

    /// Renames `stagedTempURL` to `finalFileName` inside `Originals/` and attaches it to `entryID`,
    /// all under the store lock. Attaches only if the entry still exists and is still `pendingCopy`,
    /// and refuses if `Originals/` is a symlink or `finalFileName` is not a generated name.
    @discardableResult
    public func attachStagedKeptCopy(
        entryID: UUID,
        stagedTempURL: URL,
        finalFileName: String,
        size: Int64
    ) throws -> Bool {
        guard size > 0, Self.isValidGeneratedCopyName(finalFileName),
              let finalURL = keptCopyURL(for: finalFileName) else {
            return false
        }
        guard stagedTempURL.deletingLastPathComponent().standardizedFileURL == originalsDirectory.standardizedFileURL else {
            return false
        }
        try Self.validateNotSymlink(at: directory, expectDirectory: true)
        try Self.validateNotSymlink(at: file, expectDirectory: false)
        try Self.validateNotSymlink(at: originalsDirectory, expectDirectory: true)

        let lockResult: Result<Bool, Error>
        do {
            lockResult = try POSIXFileLock.withExclusiveLock(at: lockFile, timeout: .seconds(5)) {
                Result {
                    try Self.validateNotSymlink(at: originalsDirectory, expectDirectory: true)
                    guard case .loaded(let current) = Self.readOutcome(from: file) else {
                        return false
                    }
                    var next = current
                    guard let index = next.pendingSource(entryID) else {
                        return false
                    }
                    guard let stagedSize = Self.existingRegularFileSizeNonSymlink(at: stagedTempURL),
                          stagedSize > 0, stagedSize == size else {
                        return false
                    }
                    try Self.validateNotSymlink(at: finalURL, expectDirectory: false)
                    let renameRC = stagedTempURL.withUnsafeFileSystemRepresentation { src in
                        finalURL.withUnsafeFileSystemRepresentation { dst -> Int32 in
                            guard let src, let dst else { errno = EINVAL; return -1 }
                            return Darwin.rename(src, dst)
                        }
                    }
                    guard renameRC == 0 else {
                        return false
                    }
                    next[keyPath: index].keptCopyFileName = finalFileName
                    next[keyPath: index].keptCopySize = stagedSize
                    next[keyPath: index].pendingCopy = false
                    do {
                        try writeDocument(sent: next)
                    } catch {
                        finalURL.withUnsafeFileSystemRepresentation { path in
                            if let path { _ = Darwin.unlink(path) }
                        }
                        throw error
                    }
                    let previousCopies = current.copyNames
                    let liveCopies = next.copyNames
                    removeKeptCopiesBestEffort(for: previousCopies.subtracting(liveCopies))
                    return true
                }
            }
        } catch let error as POSIXError {
            throw LuttyError.message("Could not lock shared list: \(error.localizedDescription)")
        }
        return try lockResult.get()
    }

    /// Attaches an existing kept copy in `Originals/` to `entryID` under the store lock.
    /// Attaches only if the entry still exists, is still `pendingCopy`, `Originals/` is not a symlink,
    /// `fileName` is a generated name, and the file still exists on disk with matching `size`.
    @discardableResult
    public func attachExistingKeptCopy(entryID: UUID, fileName: String, size: Int64) throws -> Bool {
        guard size > 0, Self.isValidGeneratedCopyName(fileName),
              let copyURL = keptCopyURL(for: fileName) else {
            return false
        }
        try Self.validateNotSymlink(at: directory, expectDirectory: true)
        try Self.validateNotSymlink(at: file, expectDirectory: false)
        try Self.validateNotSymlink(at: originalsDirectory, expectDirectory: true)

        let lockResult: Result<Bool, Error>
        do {
            lockResult = try POSIXFileLock.withExclusiveLock(at: lockFile, timeout: .seconds(5)) {
                Result {
                    try Self.validateNotSymlink(at: originalsDirectory, expectDirectory: true)
                    guard case .loaded(let current) = Self.readOutcome(from: file) else {
                        return false
                    }
                    var next = current
                    guard let index = next.pendingSource(entryID) else {
                        return false
                    }
                    guard let actualSize = Self.existingRegularFileSizeNonSymlink(at: copyURL),
                          actualSize > 0, actualSize == size else {
                        return false
                    }
                    next[keyPath: index].keptCopyFileName = fileName
                    next[keyPath: index].keptCopySize = actualSize
                    next[keyPath: index].pendingCopy = false
                    try writeDocument(sent: next)
                    let previousCopies = current.copyNames
                    let liveCopies = next.copyNames
                    removeKeptCopiesBestEffort(for: previousCopies.subtracting(liveCopies))
                    return true
                }
            }
        } catch let error as POSIXError {
            throw LuttyError.message("Could not lock shared list: \(error.localizedDescription)")
        }
        return try lockResult.get()
    }

    /// Clears `pendingCopy` on `entryID` under the store lock (e.g. when copying failed permanently).
    public func clearPendingCopy(entryID: UUID) throws {
        try Self.validateNotSymlink(at: directory, expectDirectory: true)
        try Self.validateNotSymlink(at: file, expectDirectory: false)

        let lockResult: Result<Void, Error>
        do {
            lockResult = try POSIXFileLock.withExclusiveLock(at: lockFile, timeout: .seconds(5)) {
                Result {
                    guard case .loaded(let current) = Self.readOutcome(from: file) else { return }
                    var next = current
                    guard let index = next.pendingSource(entryID) else { return }
                    next[keyPath: index].pendingCopy = false
                    try writeDocument(sent: next)
                }
            }
        } catch let error as POSIXError {
            throw LuttyError.message("Could not lock shared list: \(error.localizedDescription)")
        }
        try lockResult.get()
    }

    /// Removes the kept copy (and clears any pending copy) from the entry matching `id` while keeping the entry.
    /// Deletes the underlying file in `Originals/` under the lock if no other entry uses it.
    @discardableResult
    public func removeCopy(id: UUID) throws -> Bool {
        var hadCopy = false
        _ = try performLockedMutation { current in
            var next = current
            if let index = next.firstIndex(where: { $0.id == id }) {
                if next[index].sources.contains(where: { $0.keptCopyFileName != nil }) { hadCopy = true }
                next[index].discardCopies()
            }
            return (next, [], nil)
        }
        return hadCopy
    }

    /// Removes all kept copies (and clears any pending copies) across every entry while keeping the entries,
    /// and deletes all generated-name files in `Originals/` (including any preserved after a damaged list).
    /// Returns the number of entries that had a copy reference cleared.
    @discardableResult
    public func removeAllCopies() throws -> Int {
        var clearedCount = 0
        _ = try performLockedMutation(clearAllCopies: true) { current in
            var next = current
            for index in next.indices {
                if next[index].sources.contains(where: { $0.keptCopyFileName != nil }) { clearedCount += 1 }
                next[index].discardCopies()
            }
            return (next, [], nil)
        }
        return clearedCount
    }

    // MARK: - Off-Main Capture & Recording

    /// Builds a `SharedItem` off the main actor (bookmark, file size, capture date, 320 px thumbnail)
    /// and saves it to `store`. Never throws or fails the caller's export. `source` can be a virtual copy.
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
        clipSequence: ClipSequence? = nil,
        reel: ProjectUnifyState? = nil,
        reelInputs: [SharedReelInput] = [],
        projectMedia: [ProjectMediaRef]? = nil,
        date: Date = Date()
    ) async -> SharedItem? {
        // A virtual copy has no file of its own: the entry keeps the real file, with the copy's edit and which copy it was.
        let virtualCopyID = VirtualCopyKey.parts(of: source.path)?.id
        let standardizedSource = source.mediaFile.standardizedFileURL
        let standardizedOutputs = outputs.map(\.standardizedFileURL)
        let isVideo = GradeEngine.isVideo(standardizedSource)
        let canonicalSource = LibraryPathKey.normalizedFilePath(standardizedSource.path)
        let canonicalOutputs = standardizedOutputs.map { LibraryPathKey.normalizedFilePath($0.path) }
        let canonicalProject = projectPath.map { LibraryPathKey.normalizedFolderPath($0) }
        var normalizedClipSequence = clipSequence
        normalizedClipSequence?.path = canonicalSource

        let bookmark = createBookmark(for: standardizedSource)
        let statInfo = regularFileStat(at: standardizedSource)
        let metadata = try? await MediaMetadataReader.read(standardizedSource, timeout: .seconds(2))
        let fileSize = statInfo?.size ?? metadata?.fileSize
        let captureDate = metadata?.captureDate ?? metadata?.fileCreationDate

        let thumbnailSource = standardizedOutputs.first(where: { isExistingRegularFile(at: $0) }) ?? standardizedSource
        let thumbnailJPEG = await makeThumbnailJPEG(from: thumbnailSource, maxLongEdge: thumbnailMaxLongEdge)

        let needsCopy = (statInfo?.size ?? 0) > 0
            && !SharedOriginalCopies.isManagedBySavedProject(source: standardizedSource)
            && !store.isInsideOriginalsDirectory(standardizedSource)

        var item = SharedItem(
            date: date,
            isVideo: isVideo,
            originalPath: canonicalSource,
            originalBookmark: bookmark,
            originalFileSize: fileSize,
            originalModifiedSeconds: statInfo?.mtimeSeconds,
            originalModifiedNanoseconds: statInfo?.mtimeNanoseconds,
            originalFileNumber: statInfo?.inode,
            captureDate: captureDate,
            destinationID: destinationID,
            destinationName: destinationName,
            outputPaths: canonicalOutputs,
            projectID: projectID,
            projectPath: canonicalProject,
            virtualCopyID: virtualCopyID,
            virtualCopyName: virtualCopyID.map { _ in VirtualCopyNames.name(of: source.path) },
            pendingCopy: needsCopy,
            edit: edit.withoutBookmark(),
            clipSequence: normalizedClipSequence
        )
        item.reel = reel
        item.moments = reelInputs.first?.moments
        var seen = Set([canonicalSource])
        // Keep replacement footage and the Shot Match reference without adding them to the storyboard.
        var inputs = Array(reelInputs.dropFirst())
        for grade in [edit] + inputs.map(\.edit) {
            var paths = grade.pictureReplacements?.map(\.sourcePath) ?? []
            if let reference = grade.shotMatch?.reference.path { paths.append(reference) }
            for path in paths where path.hasPrefix("/") {
                let url = URL(fileURLWithPath: path).mediaFile
                guard GradeEngine.isStill(url) || GradeEngine.isVideo(url) else { continue }
                inputs.append(SharedReelInput(UnifySource(url: url), edit: .init()))
            }
        }
        let linked = contributingMedia(
            projectID: projectID, projectPath: projectPath, projectMedia: projectMedia,
            delivered: [standardizedSource] + inputs.map(\.url)
        )
        item.mediaID = linked[canonicalSource]?.id
        item.sourceForID = linked[canonicalSource]?.developedPictureID
        for path in linked.keys.sorted() {
            inputs.append(SharedReelInput(UnifySource(url: URL(fileURLWithPath: path)), edit: .init()))
        }
        for input in inputs {
            let url = input.url.mediaFile.standardizedFileURL
            let path = LibraryPathKey.normalizedFilePath(url.path)
            guard seen.insert(path).inserted else { continue }
            let identity = regularFileStat(at: url)
            var child = SharedItem(
                date: date, isVideo: GradeEngine.isVideo(url), originalPath: path,
                originalBookmark: createBookmark(for: url), originalFileSize: identity?.size,
                originalModifiedSeconds: identity?.mtimeSeconds, originalModifiedNanoseconds: identity?.mtimeNanoseconds,
                originalFileNumber: identity?.inode, outputPaths: canonicalOutputs,
                pendingCopy: (identity?.size ?? 0) > 0 && !store.isInsideOriginalsDirectory(url)
                    && !SharedOriginalCopies.isManagedBySavedProject(source: url),
                edit: input.edit
            )
            child.mediaID = linked[path]?.id
            child.sourceForID = linked[path]?.developedPictureID
            child.moments = input.moments
            item.additionalSources.append(child)
        }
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
            pictureReplacements: grade.pictureReplacements.isEmpty ? nil : grade.pictureReplacements,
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
        originalsDirectory: URL? = nil,
        requiresSameTime: Bool = false
    ) -> ResolvedSharedItem {
        let resolvedOriginalsDir = originalsDirectory
            ?? thumbnailsDirectory.deletingLastPathComponent().appending(path: "Originals", directoryHint: .isDirectory)

        func isUsableOriginal(_ candidate: URL) -> Bool {
            let standardized = candidate.standardizedFileURL
            guard !VolumeSpace.isUnmountedVolumePath(standardized) else { return false }
            guard isExistingRegularFile(at: standardized) else { return false }
            guard !isURL(standardized, insideDirectory: resolvedOriginalsDir) else { return false }
            guard !isReplacedByCopy(standardized, of: item, in: resolvedOriginalsDir) else { return false }
            guard !isFinishedCopy(standardized, of: item) else { return false }
            return switch comparison(of: standardized, with: item) {
            case .same: true
            case .newTime: !requiresSameTime
            case .different: false
            }
        }

        var resolvedOriginal: URL?
        var isUnmounted = false

        if let rawPath = item.originalPath, !rawPath.isEmpty {
            let pathURL = URL(fileURLWithPath: rawPath).mediaFile.standardizedFileURL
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

        if resolvedOriginal == nil, !isUnmounted, let moved = movedOriginal(of: item), isUsableOriginal(moved) {
            resolvedOriginal = moved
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
    /// A file with only a new modification time is compared with the kept copy, when there is one.
    /// If the file at the old path is not the original, falls through to the bookmark before reporting missing.
    public static func resolveForOpen(
        _ item: SharedItem,
        thumbnailsDirectory: URL,
        originalsDirectory: URL? = nil
    ) async -> ResolvedSharedItem {
        let resolvedOriginalsDir = originalsDirectory
            ?? thumbnailsDirectory.deletingLastPathComponent().appending(path: "Originals", directoryHint: .isDirectory)

        func matchesOriginalIdentity(_ candidate: URL) async -> Bool {
            let standardized = candidate.standardizedFileURL
            guard !VolumeSpace.isUnmountedVolumePath(standardized) else { return false }
            guard isExistingRegularFile(at: standardized) else { return false }
            guard !isURL(standardized, insideDirectory: resolvedOriginalsDir) else { return false }
            guard !isReplacedByCopy(standardized, of: item, in: resolvedOriginalsDir) else { return false }
            guard !isFinishedCopy(standardized, of: item) else { return false }
            switch comparison(of: standardized, with: item) {
            case .same: break
            case .different: return false
            case .newTime:
                if let copy = keptCopy(of: item, in: resolvedOriginalsDir) {
                    return SharedOriginalCopies.haveSameContents(copy.url, standardized)
                }
                // A different file can have the same byte count. Require an explicit relink.
                return false
            }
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
            let pathURL = URL(fileURLWithPath: rawPath).mediaFile.standardizedFileURL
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

        if resolvedOriginal == nil, !isUnmounted, let moved = movedOriginal(of: item),
           await matchesOriginalIdentity(moved) {
            resolvedOriginal = moved
        }

        return makeResolvedItem(
            item: item,
            resolvedOriginal: resolvedOriginal,
            isUnmounted: isUnmounted,
            thumbnailsDirectory: thumbnailsDirectory,
            originalsDirectory: resolvedOriginalsDir
        )
    }

    /// Where the file with the recorded number is now, on the disk of the old place. macOS follows a bookmark to
    /// whatever file has the old place, so a bookmark can't find a moved original once another file is there.
    /// The number may belong to another file by now, so callers still have to compare it. Files in the Trash don't count.
    private static func movedOriginal(of item: SharedItem) -> URL? {
        guard let number = item.originalFileNumber, let path = item.originalPath, !path.isEmpty else { return nil }
        var folder = URL(fileURLWithPath: path).mediaFile.deletingLastPathComponent()
        while folder.path != "/", !FileManager.default.fileExists(atPath: folder.path) { folder.deleteLastPathComponent() }
        var info = Darwin.stat()
        guard stat(folder.path, &info) == 0 else { return nil }
        let descriptor = Darwin.open("/.vol/\(info.st_dev)/\(number)", O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { _ = Darwin.close(descriptor) }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return nil }
        let found = URL(fileURLWithPath: String(cString: buffer)).standardizedFileURL
        return found.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" } ? nil : found
    }

    private enum OriginalComparison {
        case same
        /// The size is the same and the modification time isn't, which happens to a file nobody edited too.
        case newTime
        case different
    }

    /// Compares size and modification time with what was recorded. Not the inode, which can change when a card is put back.
    private static func comparison(of url: URL, with item: SharedItem) -> OriginalComparison {
        guard item.originalFileSize != nil || item.originalModifiedSeconds != nil else { return .same }
        guard let stat = regularFileStat(at: url) else { return .different }
        if let size = item.originalFileSize, stat.size != size { return .different }
        if let seconds = item.originalModifiedSeconds {
            if stat.mtimeSeconds != seconds { return .newTime }
            if let nanoseconds = item.originalModifiedNanoseconds, stat.mtimeNanoseconds != nanoseconds { return .newTime }
        }
        return .same
    }

    /// A camera or phone file in Lutty's cache is deleted later without asking, so its kept copy is the original.
    private static func isReplacedByCopy(_ file: URL, of item: SharedItem, in originalsDirectory: URL) -> Bool {
        SharedOriginalCopies.isInCache(file) && keptCopy(of: item, in: originalsDirectory) != nil
    }

    /// The kept copy of `item` and its size, when it is on disk.
    private static func keptCopy(of item: SharedItem, in originalsDirectory: URL) -> (url: URL, bytes: Int64)? {
        guard let fileName = item.keptCopyFileName,
              isValidGeneratedCopyName(fileName),
              (try? validateNotSymlink(at: originalsDirectory.deletingLastPathComponent(), expectDirectory: true)) != nil,
              (try? validateNotSymlink(at: originalsDirectory, expectDirectory: true)) != nil else { return nil }
        let candidate = originalsDirectory.appending(path: fileName)
        guard !isFinishedCopy(candidate, of: item),
              let size = existingRegularFileSizeNonSymlink(at: candidate), size > 0,
              item.keptCopySize.map({ $0 == size }) ?? true else { return nil }
        return (candidate, size)
    }

    package static func regularFileStat(at url: URL) -> FileStatIdentity? {
        let resolved = url.mediaFile.resolvingSymlinksInPath().standardizedFileURL
        var info = Darwin.stat()
        let rc = resolved.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return stat(path, &info)
        }
        guard rc == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return FileStatIdentity(stat: info)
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

        let copy = keptCopy(of: item, in: originalsDirectory)

        return ResolvedSharedItem(
            item: item,
            resolvedOriginalURL: resolvedOriginal,
            isOriginalUnmountedVolume: isUnmounted,
            resolvedOutputURLs: resolvedOutputs,
            resolvedProjectURL: resolvedProject,
            thumbnailURL: thumbURL,
            keptCopyURL: copy?.url,
            keptCopyBytes: copy?.bytes
        )
    }

    /// True if `candidate` matches one of `item`'s finished exported files (never allowed as the original).
    public static func isFinishedCopy(_ candidate: URL, of item: SharedItem) -> Bool {
        let key = LibraryPathKey.normalizedFilePath(candidate.standardizedFileURL.path)
        return item.outputPaths.contains { path in
            if LibraryPathKey.normalizedFilePath(path) == key { return true }
            let output = URL(fileURLWithPath: path)
            guard let a = regularFileStat(at: candidate), let b = regularFileStat(at: output) else { return false }
            return a.device == b.device && a.inode == b.inode
        }
    }

    public static func createBookmark(for url: URL) -> Data? {
        let standardized = url.mediaFile.standardizedFileURL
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
        guard (try? Self.validateNotSymlink(at: directory, expectDirectory: true)) != nil,
              (try? Self.validateNotSymlink(at: originalsDirectory, expectDirectory: true)) != nil else {
            return
        }
        for fileName in fileNames {
            guard Self.isValidGeneratedCopyName(fileName),
                  let url = keptCopyURL(for: fileName),
                  Self.existingRegularFileSizeNonSymlink(at: url) != nil else { continue }
            url.withUnsafeFileSystemRepresentation { path in
                if let path { _ = Darwin.unlink(path) }
            }
        }
    }

    private func removeAllKeptCopiesBestEffort() {
        guard (try? Self.validateNotSymlink(at: directory, expectDirectory: true)) != nil,
              (try? Self.validateNotSymlink(at: originalsDirectory, expectDirectory: true)) != nil else {
            return
        }
        let dir = originalsDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil
        ) else { return }
        for url in files {
            let name = url.lastPathComponent
            // Only delete valid generated-name regular files; never follow symlinks or touch locks/temps.
            guard Self.isValidGeneratedCopyName(name),
                  Self.existingRegularFileSizeNonSymlink(at: url) != nil else { continue }
            url.withUnsafeFileSystemRepresentation { path in
                if let path { _ = Darwin.unlink(path) }
            }
        }
    }

    // MARK: - Hardened Atomic I/O

    /// `droppable` names the entries over the limit that can go although they have a kept copy. Without it none go.
    private func performLockedMutation(
        thumbnailJPEG: Data? = nil,
        droppable: Set<UUID>? = nil,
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
                        try Self.moveDamagedFileAside(file)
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
                    if let droppable, next.count > limit {
                        var kept = Array(next.prefix(limit))
                        var copies = kept.copyNames
                        for item in next.dropFirst(limit) {
                            // Its copy may be the only original left, and no newer entry keeps it.
                            let names = Set(item.sources.compactMap(\.keptCopyFileName))
                            if !droppable.contains(item.id), !names.isSubset(of: copies) {
                                copies.formUnion(names)
                                kept.append(item)
                            } else {
                                removedIDs.append(item.id)
                            }
                        }
                        next = kept
                    }
                    try writeDocument(sent: next)
                    if clearAllThumbnails {
                        removeAllThumbnailsBestEffort()
                    } else {
                        removeThumbnailsBestEffort(for: removedIDs)
                    }
                    let previousCopies = current.copyNames
                    let liveCopies = next.copyNames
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
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let document = DiskDocument(version: Self.currentVersion, sent: sent)
        var data = try encoder.encode(document)
        data.append(0x0A)
        guard data.count <= Self.maximumFileBytes else {
            throw LuttyError.message("The shared list exceeds the size limit.")
        }
        try Self.writePrivateAtomicFile(data, to: file, in: directory)
    }

    /// Throws when it can't be moved. Writing a new list over it would leave nothing to say its copies are still needed.
    private static func moveDamagedFileAside(_ file: URL) throws {
        let base = file.deletingPathExtension()
        let aside = base.appendingPathExtension("unreadable-\(UUID().uuidString.prefix(8)).json")
        try FileManager.default.moveItem(at: file, to: aside)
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

    package static func validateNotSymlink(at url: URL, expectDirectory: Bool) throws {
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
