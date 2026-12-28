import Darwin
import Foundation
import LuttyFoundation

/// Which kind of source an arrival came from.
public enum ArrivalSourceKind: String, Codable, Hashable, CaseIterable, Sendable {
    case card, iphone, photos, folder

    public var phrase: String {
        switch self {
        case .card: "your camera card"
        case .iphone: "your iPhone"
        case .photos: "Apple Photos"
        case .folder: "your watched folder"
        }
    }

    public var title: String {
        switch self {
        case .card: "Camera Card"
        case .iphone: "iPhone"
        case .photos: "Apple Photos"
        case .folder: "Watched Folder"
        }
    }
}

public enum ArrivalItemOutcome: String, Codable, Equatable, Sendable {
    case drafted
    case passedOver = "passed over"
}

public struct ArrivalHandledItem: Codable, Equatable, Identifiable, Sendable {
    public var id: RollItem.ID
    public var source: ArrivalSourceKind
    public var sourceKey: String
    public var outcome: ArrivalItemOutcome
    public var draftID: UUID?
    public var updatedAt: Date
    public var fileKeys: [String]?
    public var takenMs: UInt64?

    public init(
        id: RollItem.ID, source: ArrivalSourceKind, sourceKey: String, outcome: ArrivalItemOutcome,
        draftID: UUID? = nil, updatedAt: Date = Date(), fileKeys: [String]? = nil, takenMs: UInt64? = nil
    ) {
        self.id = id; self.source = source; self.sourceKey = sourceKey; self.outcome = outcome
        self.draftID = draftID; self.updatedAt = updatedAt
        self.fileKeys = (fileKeys?.isEmpty == false) ? fileKeys : nil
        self.takenMs = takenMs
    }
}

public struct PendingArrivalDraft: Codable, Equatable, Sendable {
    public var projectID: UUID
    public var source: ArrivalSourceKind
    public var sourceKey: String
    public var itemIDs: [RollItem.ID]
    public var passedOverIDs: [RollItem.ID]
    public var itemFileKeys: [RollItem.ID: [String]]?
    public var itemTakenMs: [RollItem.ID: UInt64]?
    public var startedAt: Date

    public init(
        projectID: UUID, source: ArrivalSourceKind, sourceKey: String,
        itemIDs: [RollItem.ID], passedOverIDs: [RollItem.ID],
        itemFileKeys: [RollItem.ID: [String]]? = nil, itemTakenMs: [RollItem.ID: UInt64]? = nil,
        startedAt: Date = Date()
    ) {
        self.projectID = projectID; self.source = source; self.sourceKey = sourceKey
        self.itemIDs = itemIDs; self.passedOverIDs = passedOverIDs
        self.itemFileKeys = (itemFileKeys?.isEmpty == false) ? itemFileKeys : nil
        self.itemTakenMs = (itemTakenMs?.isEmpty == false) ? itemTakenMs : nil
        self.startedAt = startedAt
    }
}

public struct ArrivalSourceFailure: Codable, Equatable, Identifiable, Sendable {
    public var id: String { sourceKey }
    public var source: ArrivalSourceKind
    public var sourceKey: String
    public var consecutiveFailures: Int
    public var lastReason: String
    public var reportedNotice: Bool
    public var updatedAt: Date

    public init(
        source: ArrivalSourceKind, sourceKey: String, consecutiveFailures: Int,
        lastReason: String, reportedNotice: Bool = false, updatedAt: Date = Date()
    ) {
        self.source = source; self.sourceKey = sourceKey; self.consecutiveFailures = consecutiveFailures
        self.lastReason = lastReason; self.reportedNotice = reportedNotice; self.updatedAt = updatedAt
    }
}

public struct ArrivalRecordSnapshot: Equatable, Sendable {
    public var photoSince: [String: Date]
    public var seenCards: Set<String>
    public var cardEvictedThrough: [String: CameraClock]
    public var initialisedFolders: Set<String>
    public var items: [ArrivalHandledItem]
    public var pending: [PendingArrivalDraft]
    public var sourceFailures: [String: ArrivalSourceFailure]

    public init(
        photoSince: [String: Date] = [:], seenCards: Set<String> = [],
        cardEvictedThrough: [String: CameraClock] = [:], initialisedFolders: Set<String> = [],
        items: [ArrivalHandledItem] = [], pending: [PendingArrivalDraft] = [],
        sourceFailures: [String: ArrivalSourceFailure] = [:]
    ) {
        self.photoSince = photoSince; self.seenCards = seenCards
        self.cardEvictedThrough = cardEvictedThrough; self.initialisedFolders = initialisedFolders
        self.items = items; self.pending = pending; self.sourceFailures = sourceFailures
    }

    public var handledIDs: Set<RollItem.ID> { Set(items.map(\.id)) }
    public var handledFileKeys: Set<String> {
        items.reduce(into: Set<String>()) { if let k = $1.fileKeys { $0.formUnion(k) } }
    }
    public var activeProblems: [ArrivalSourceFailure] {
        sourceFailures.values
            .filter { $0.consecutiveFailures >= ArrivalDraftStore.failureNoticeThreshold }
            .sorted { $0.updatedAt > $1.updatedAt }
    }
}

/// One small JSON file recording per-source starting points, handled items, in-flight draft IDs, and failure counts.
/// Shared across every open copy of Lutty and `lutty-cli` with POSIX file locks.
public final class ArrivalDraftStore: Sendable {
    public static let failureNoticeThreshold = 3
    private static let maximumFileBytes: Int64 = 16 << 20

    private struct Contents: Codable {
        var version = 1
        var photoSince: [String: Date] = [:]
        var seenCards: Set<String> = []
        var cardEvictedThrough: [String: UInt64] = [:]
        var initialisedFolders: Set<String> = []
        var items: [ArrivalHandledItem] = []
        var pending: [PendingArrivalDraft] = []
        var sourceFailures: [String: ArrivalSourceFailure] = [:]
    }

    public let file: URL
    public let prepareLockFile: URL
    private let recordLockFile: URL
    private let limit: Int

    public init(file: URL, limit: Int = 20_000) {
        let standardized = file.standardizedFileURL
        self.file = standardized
        self.recordLockFile = standardized.appendingPathExtension("lock")
        self.prepareLockFile = standardized.deletingLastPathComponent()
            .appending(path: ".\(standardized.lastPathComponent).prepare.lock")
        self.limit = max(1, limit)
    }

    public static func defaultFile(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let raw = environment["LUTTY_ARRIVAL_RECORD_FILE"]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return URL(fileURLWithPath: raw).standardizedFileURL
        }
        return CameraFolders.base("LUTTY_STATE_DIR", or: .applicationSupportDirectory, environment: environment)
            .appending(path: "arrival-drafts.json").standardizedFileURL
    }

    public static var standard: ArrivalDraftStore { ArrivalDraftStore(file: defaultFile()) }

    public func withPrepareLock<T: Sendable>(
        timeout: Duration = .seconds(60), _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        try await POSIXFileLock.withExclusiveLockAsync(
            at: prepareLockFile, createParentDirectory: true, timeout: timeout, operation
        )
    }

    /// Strictly read-only snapshot; creates no files and acquires no lock. Suitable for `--dry-run` and `--list`.
    public func snapshot() -> ArrivalRecordSnapshot {
        let c = loadReadOnly()
        return ArrivalRecordSnapshot(
            photoSince: c.photoSince, seenCards: c.seenCards,
            cardEvictedThrough: c.cardEvictedThrough.mapValues { CameraClock(milliseconds: $0) },
            initialisedFolders: c.initialisedFolders,
            items: c.items, pending: c.pending, sourceFailures: c.sourceFailures
        )
    }

    public func photoSince(_ sourceKey: String) -> Date? { loadReadOnly().photoSince[sourceKey] }
    public func isCardSeen(_ sourceKey: String) -> Bool { loadReadOnly().seenCards.contains(sourceKey) }
    public func isFolderInitialised(_ sourceKey: String) -> Bool { loadReadOnly().initialisedFolders.contains(sourceKey) }

    /// Saves the real UTC switch-on time for `"photos"` or `"iphone"`.
    @discardableResult
    public func setPhotoSince(_ sourceKey: String, date: Date, overwrite: Bool = false) throws -> Date {
        try mutate { c in
            if overwrite || c.photoSince[sourceKey] == nil { c.photoSince[sourceKey] = date }
            return c.photoSince[sourceKey] ?? date
        }
    }

    public func markCardSeen(
        _ sourceKey: String, passedOver: [(id: RollItem.ID, takenMs: UInt64)], now: Date = Date()
    ) throws {
        try mutate { c in
            c.seenCards.insert(sourceKey)
            appendPassedOver(passedOver.map { ($0.id, nil, $0.takenMs) }, source: .card, sourceKey: sourceKey, into: &c, now: now)
        }
    }

    public func markFolderInitialised(
        _ sourceKey: String, seenItems: [(id: RollItem.ID, fileKeys: [String])], now: Date = Date()
    ) throws {
        try mutate { c in
            c.initialisedFolders.insert(sourceKey)
            appendPassedOver(seenItems.map { ($0.id, $0.fileKeys, nil) }, source: .folder, sourceKey: sourceKey, into: &c, now: now)
        }
    }

    /// Clears a source's saved starting point when switched off so turning it on again starts afresh.
    public func clearStartingPoint(for kind: ArrivalSourceKind, key: String? = nil) throws {
        try mutate { c in
            switch kind {
            case .photos: c.photoSince.removeValue(forKey: "photos")
            case .iphone: c.photoSince.removeValue(forKey: "iphone")
            case .folder: if let key { c.initialisedFolders.remove(key) } else { c.initialisedFolders.removeAll() }
            case .card: break
            }
        }
    }

    public func beginPending(_ pending: PendingArrivalDraft) throws {
        try beginPending([pending])
    }

    public func beginPending(_ entries: [PendingArrivalDraft]) throws {
        let ids = Set(entries.map(\.projectID))
        try mutate { c in
            c.pending.removeAll { ids.contains($0.projectID) }
            c.pending.append(contentsOf: entries)
        }
    }

    public func completePending(projectID: UUID, now: Date = Date()) throws {
        try mutate { c in
            let entries = c.pending.filter { $0.projectID == projectID }
            c.pending.removeAll { $0.projectID == projectID }
            for entry in entries { recordCompletion(of: entry, into: &c, now: now) }
        }
    }

    public func abortPending(projectID: UUID) throws {
        try mutate { c in c.pending.removeAll { $0.projectID == projectID } }
    }

    @discardableResult
    public func reconcilePending(draftExists: @Sendable (UUID) async -> Bool, now: Date = Date()) async throws -> [UUID] {
        let pendingEntries = loadReadOnly().pending
        guard !pendingEntries.isEmpty else { return [] }
        var confirmed: Set<UUID> = []
        for entry in pendingEntries where await draftExists(entry.projectID) { confirmed.insert(entry.projectID) }
        let confirmedIDs = confirmed, checkedIDs = Set(pendingEntries.map(\.projectID))
        return try mutate { c in
            var reconciled: [UUID] = []
            c.pending = c.pending.filter { entry in
                guard checkedIDs.contains(entry.projectID) else { return true }
                if confirmedIDs.contains(entry.projectID) {
                    recordCompletion(of: entry, into: &c, now: now)
                    if !reconciled.contains(entry.projectID) { reconciled.append(entry.projectID) }
                }
                return false
            }
            return reconciled
        }
    }

    @discardableResult
    public func recordSourceFailure(
        source: ArrivalSourceKind, sourceKey: String, reason: String, now: Date = Date()
    ) throws -> (failure: ArrivalSourceFailure, shouldNotify: Bool) {
        try mutate { c in
            var entry = c.sourceFailures[sourceKey] ?? ArrivalSourceFailure(
                source: source, sourceKey: sourceKey, consecutiveFailures: 0, lastReason: reason, updatedAt: now
            )
            entry.consecutiveFailures += 1; entry.lastReason = reason; entry.updatedAt = now
            let shouldNotify = entry.consecutiveFailures >= Self.failureNoticeThreshold && !entry.reportedNotice
            if shouldNotify { entry.reportedNotice = true }
            c.sourceFailures[sourceKey] = entry
            return (entry, shouldNotify)
        }
    }

    public func clearSourceFailure(sourceKey: String) throws {
        try mutate { c in c.sourceFailures.removeValue(forKey: sourceKey) }
    }

    @discardableResult
    public func forget(_ id: RollItem.ID) throws -> Bool {
        try mutate { c in
            let before = c.items.count
            c.items.removeAll { $0.id == id }
            return c.items.count != before
        }
    }

    // MARK: - Persistence

    private func appendPassedOver(
        _ entries: [(id: RollItem.ID, fileKeys: [String]?, takenMs: UInt64?)],
        source: ArrivalSourceKind, sourceKey: String, into c: inout Contents, now: Date
    ) {
        let alreadyHandled = Set(c.items.map(\.id))
        var seen: Set<RollItem.ID> = []
        for entry in entries where !alreadyHandled.contains(entry.id) && seen.insert(entry.id).inserted {
            c.items.append(ArrivalHandledItem(
                id: entry.id, source: source, sourceKey: sourceKey, outcome: .passedOver,
                updatedAt: now, fileKeys: entry.fileKeys, takenMs: entry.takenMs
            ))
        }
        trim(&c)
    }

    private func recordCompletion(of entry: PendingArrivalDraft, into c: inout Contents, now: Date) {
        let keysMap = entry.itemFileKeys ?? [:], takenMap = entry.itemTakenMs ?? [:]
        var seen: Set<RollItem.ID> = []
        for (ids, outcome) in [(entry.itemIDs, ArrivalItemOutcome.drafted), (entry.passedOverIDs, ArrivalItemOutcome.passedOver)] {
            for id in ids where seen.insert(id).inserted {
                c.items.removeAll { $0.id == id }
                c.items.append(ArrivalHandledItem(
                    id: id, source: entry.source, sourceKey: entry.sourceKey, outcome: outcome,
                    draftID: entry.projectID, updatedAt: now, fileKeys: keysMap[id], takenMs: takenMap[id]
                ))
            }
        }
        if entry.source == .card { c.seenCards.insert(entry.sourceKey) }
        c.sourceFailures.removeValue(forKey: entry.sourceKey)
        trim(&c)
    }

    private func trim(_ c: inout Contents) {
        while c.items.count > limit {
            let evicted = c.items.removeFirst()
            if evicted.source == .card, let takenMs = evicted.takenMs {
                c.cardEvictedThrough[evicted.sourceKey] = max(c.cardEvictedThrough[evicted.sourceKey] ?? 0, takenMs)
            }
        }
    }

    @discardableResult
    private func mutate<T>(_ body: (inout Contents) -> T) throws -> T {
        try POSIXFileLock.withExclusiveLock(at: recordLockFile, createParentDirectory: true, timeout: .seconds(5)) {
            var contents = try loadForMutation()
            let result = body(&contents)
            try writeAtomically(contents)
            return result
        }
    }

    private func loadReadOnly() -> Contents {
        guard let info = FileStatIdentity.stat(at: file),
              (info.mode & S_IFMT) == S_IFREG, info.size > 0, info.size < Self.maximumFileBytes,
              let data = try? Data(contentsOf: file),
              let decoded = try? Self.makeDecoder().decode(Contents.self, from: data),
              decoded.version == 1 else { return Contents() }
        return decoded
    }

    private func loadForMutation() throws -> Contents {
        guard let info = FileStatIdentity.stat(at: file) else { return Contents() }
        if (info.mode & S_IFMT) == S_IFLNK { throw POSIXError(.ELOOP) }
        guard (info.mode & S_IFMT) == S_IFREG else { throw POSIXError(.EINVAL) }
        let data = try Data(contentsOf: file)
        if let decoded = try? Self.makeDecoder().decode(Contents.self, from: data), decoded.version == 1 { return decoded }
        let aside = file.deletingPathExtension().appendingPathExtension("\(UUID().uuidString).damaged.json")
        try FileManager.default.moveItem(at: file, to: aside)
        LuttyLog.library.error("The arrival drafts record could not be read and was put aside.")
        return Contents()
    }

    private func writeAtomically(_ contents: Contents) throws {
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var data = try Self.makeEncoder().encode(contents)
        data.append(0x0A)
        let tempURL = directory.appending(path: ".\(file.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = tempURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, mode_t(0o600))
        }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var closed = false
        defer { if !closed { _ = Darwin.close(fd) } }
        do {
            try data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < raw.count {
                    let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                    if n < 0, errno == EINTR { continue }
                    guard n > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    offset += n
                }
            }
            if Darwin.fsync(fd) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            closed = true
            if Darwin.close(fd) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if let existing = FileStatIdentity.stat(at: file), (existing.mode & S_IFMT) == S_IFLNK { throw POSIXError(.ELOOP) }
            let rc = tempURL.withUnsafeFileSystemRepresentation { src in
                file.withUnsafeFileSystemRepresentation { dst -> Int32 in
                    guard let src, let dst else { errno = EINVAL; return -1 }
                    return Darwin.rename(src, dst)
                }
            }
            guard rc == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    private static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
