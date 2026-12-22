import Darwin
import Foundation
import os

/// One preset entry inside a named `ExportSet`.
public struct ExportSetMember: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var preset: String
    public var aspect: String
    /// The person's own choice, or nil to follow the surrounding export.
    public var location: Bool?
    /// Set only on members saved before location became opt-in, whose preset then included it by default.
    /// Written on every save, so a member without it on disk is known to be from before.
    public private(set) var includedLocationBeforeOptIn: Bool
    public var settings: [String: String]
    public var stillSettings: [String: String]?
    public var videoSettings: [String: String]?

    public init(
        id: UUID = UUID(),
        preset: String,
        aspect: String = "set",
        location: Bool? = nil,
        settings: [String: String] = [:],
        stillSettings: [String: String]? = nil,
        videoSettings: [String: String]? = nil
    ) {
        self.includedLocationBeforeOptIn = false
        self.id = id
        self.preset = preset
        self.aspect = aspect
        self.location = location
        self.settings = settings
        self.stillSettings = stillSettings
        self.videoSettings = videoSettings
    }

    private enum CodingKeys: String, CodingKey {
        case id, preset, aspect, location, includedLocationBeforeOptIn, settings, stillSettings, videoSettings
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        preset = try container.decode(String.self, forKey: .preset)
        aspect = try container.decodeIfPresent(String.self, forKey: .aspect) ?? "set"
        location = try container.decodeIfPresent(Bool.self, forKey: .location)
        includedLocationBeforeOptIn = try container.decodeIfPresent(Bool.self, forKey: .includedLocationBeforeOptIn)
            ?? ExportPresetCatalog.includedLocationBeforeOptIn.contains(preset)
        settings = try container.decodeIfPresent([String: String].self, forKey: .settings) ?? [:]
        stillSettings = try container.decodeIfPresent([String: String].self, forKey: .stillSettings)
        videoSettings = try container.decodeIfPresent([String: String].self, forKey: .videoSettings)
    }

    /// Resolves the effective preset settings for `source`, honoring media-specific overrides when present.
    public func resolvedSettings(for source: URL) -> [String: String] {
        (GradeEngine.isVideo(source) ? videoSettings : stillSettings) ?? settings
    }

    /// Resolves whether location metadata should be included for this member.
    public func resolvedLocation(defaultLocation: Bool) -> Bool {
        location ?? defaultLocation
    }

    /// What this member does when neither it nor the export around it says: the person's setting, except for a
    /// saved preset, which has its own choice, or a member kept from before location became opt-in.
    public func defaultLocation(following choice: ExportLocationChoice = .current()) -> Bool {
        (includedLocationBeforeOptIn && ExportPresetCatalog.includedLocationBeforeOptIn.contains(preset))
            || Self.defaultLocation(forPreset: preset, following: choice)
    }

    /// Whether an export with this preset includes location when nothing around it says. The one place that reads
    /// the setting: the app, the command line and export sets all ask here.
    public static func defaultLocation(
        forPreset preset: String, following choice: ExportLocationChoice = .current()
    ) -> Bool {
        if let definition = ExportPresetCatalog.definition(for: preset) {
            // The prototype preset can't carry location, so asking it to would fail the export.
            return definition.id != "prototype" && (definition.defaultIncludeLocation || choice.includesLocation)
        }
        if preset.hasPrefix(UserExportPreset.idPrefix),
           let saved = UserExportPresetStore.shared.preset(id: preset) {
            return saved.includeLocation
        }
        return false
    }
}

/// A named, ordered collection of export presets run together as one export group.
public struct ExportSet: Codable, Equatable, Hashable, Identifiable, Sendable {
    public static let maxNameLength = 120
    public static let maxMemberCount = 20
    public static let validAspects: Set<String> = ["keep", "set"]

    public static let validPresetIDs: Set<String> = Set(
        ExportPresetCatalog.all
            .filter { $0.category != .utility }
            .map(\.id)
    )

    /// Returns whether `id` is a supported built-in or currently saved `user:` preset ID (never `"prototype"`).
    public static func isSupportedPresetID(_ id: String, store: UserExportPresetStore = .shared) -> Bool {
        guard id != "prototype" else { return false }
        if validPresetIDs.contains(id) { return true }
        if id.hasPrefix(UserExportPreset.idPrefix) {
            return store.preset(id: id) != nil
        }
        return false
    }

    public var id: UUID
    public var name: String
    public var members: [ExportSetMember]
    public var isBuiltIn: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        members: [ExportSetMember],
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.members = members
        self.isBuiltIn = isBuiltIn
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, members, isBuiltIn
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decode(String.self, forKey: .name)
        members = try container.decode([ExportSetMember].self, forKey: .members)
        isBuiltIn = try container.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
    }

    /// Built-in starter export sets shipped with Lutty.
    public static let builtIn: [ExportSet] = [
        ExportSet(
            id: UUID(uuidString: "A1E5F100-0001-4000-8000-000000000001")!,
            name: "Video + Vertical + Poster",
            members: [
                ExportSetMember(
                    id: UUID(uuidString: "A1E5F100-0001-4000-8000-000000000101")!,
                    preset: "youtube-1080p",
                    aspect: "set"
                ),
                ExportSetMember(
                    id: UUID(uuidString: "A1E5F100-0001-4000-8000-000000000102")!,
                    preset: "instagram-reel",
                    aspect: "set"
                ),
                ExportSetMember(
                    id: UUID(uuidString: "A1E5F100-0001-4000-8000-000000000103")!,
                    preset: "poster-frame",
                    aspect: "set"
                ),
            ],
            isBuiltIn: true
        ),
        ExportSet(
            id: UUID(uuidString: "A1E5F100-0002-4000-8000-000000000002")!,
            name: "Social Photo Pack",
            members: [
                ExportSetMember(
                    id: UUID(uuidString: "A1E5F100-0002-4000-8000-000000000201")!,
                    preset: "instagram-feed",
                    aspect: "set"
                ),
                ExportSetMember(
                    id: UUID(uuidString: "A1E5F100-0002-4000-8000-000000000202")!,
                    preset: "instagram-portrait",
                    aspect: "set"
                ),
                ExportSetMember(
                    id: UUID(uuidString: "A1E5F100-0002-4000-8000-000000000203")!,
                    preset: "instagram-story",
                    aspect: "set"
                ),
            ],
            isBuiltIn: true
        ),
    ]

    /// Returns a normalized copy of this set or throws `LuttyError.message` if invalid.
    public func validated() throws -> ExportSet {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LuttyError.message("Export set name cannot be empty.")
        }
        guard trimmed.count <= Self.maxNameLength else {
            throw LuttyError.message("Export set name must be \(Self.maxNameLength) characters or fewer.")
        }
        guard !members.isEmpty else {
            throw LuttyError.message("An export set must include at least one preset.")
        }
        guard members.count <= Self.maxMemberCount else {
            throw LuttyError.message("An export set can include at most \(Self.maxMemberCount) presets.")
        }
        var seenMemberIDs: Set<UUID> = []
        for member in members {
            guard seenMemberIDs.insert(member.id).inserted else {
                throw LuttyError.message("Export set contains duplicate preset member IDs.")
            }
            if member.preset == "prototype" {
                throw LuttyError.message("Preset 'prototype' is not supported in export sets.")
            }
            guard Self.isSupportedPresetID(member.preset) else {
                throw LuttyError.message("Unknown export preset '\(member.preset)'.")
            }
            guard Self.validAspects.contains(member.aspect) else {
                throw LuttyError.message("Export aspect must be keep or set.")
            }
        }
        return ExportSet(id: id, name: trimmed, members: members, isBuiltIn: isBuiltIn)
    }

    /// Validates all structural fields except preset recognition, allowing forward-compatible
    /// preservation of v1 sets that reference presets added by newer versions of Lutty.
    fileprivate func validatedStructurePreservingUnknownPresets() throws -> (set: ExportSet, hasUnknownPreset: Bool) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LuttyError.message("Export set name cannot be empty.")
        }
        guard trimmed.count <= Self.maxNameLength else {
            throw LuttyError.message("Export set name must be \(Self.maxNameLength) characters or fewer.")
        }
        guard !members.isEmpty else {
            throw LuttyError.message("An export set must include at least one preset.")
        }
        guard members.count <= Self.maxMemberCount else {
            throw LuttyError.message("An export set can include at most \(Self.maxMemberCount) presets.")
        }
        var seenMemberIDs: Set<UUID> = []
        var hasUnknownPreset = false
        for member in members {
            guard seenMemberIDs.insert(member.id).inserted else {
                throw LuttyError.message("Export set contains duplicate preset member IDs.")
            }
            let presetTrimmed = member.preset.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !presetTrimmed.isEmpty else {
                throw LuttyError.message("Export set preset cannot be empty.")
            }
            guard Self.validAspects.contains(member.aspect) else {
                throw LuttyError.message("Export aspect must be keep or set.")
            }
            if member.preset == "prototype" {
                throw LuttyError.message("Preset 'prototype' is not supported in export sets.")
            }
            if !Self.isSupportedPresetID(member.preset) {
                hasUnknownPreset = true
            }
        }
        return (ExportSet(id: id, name: trimmed, members: members, isBuiltIn: isBuiltIn), hasUnknownPreset)
    }

    /// Human-readable title for a canonical export preset ID or saved `user:` preset ID.
    public static func presetTitle(for id: String) -> String {
        if let definition = ExportPresetCatalog.definition(for: id) {
            return definition.title
        }
        if id.hasPrefix(UserExportPreset.idPrefix),
           let saved = UserExportPresetStore.shared.preset(id: id) {
            return saved.name
        }
        return id
    }
}

// MARK: - Choosing the set Export uses

extension ExportSet {
    /// Whether at least one member preset can export `mediaKind` (`UX-106`).
    public func supports(_ mediaKind: ExportMediaKind) -> Bool {
        members.contains { ExportPresetCatalog.supports(presetID: $0.preset, isVideo: mediaKind == .video) }
    }

    /// The sets with at least one member preset that can export `mediaKind`, in order.
    public static func sets(_ sets: [ExportSet], matching mediaKind: ExportMediaKind) -> [ExportSet] {
        sets.filter { $0.supports(mediaKind) }
    }

    /// The one set Export › Sets shows and Export uses, so the panel never shows one set while Export runs another.
    ///
    /// The chosen set wins when it fits `mediaKind`, or when the person deliberately chose it although it doesn't
    /// (`keepsUnmatchedChoice`, e.g. from Show All). Otherwise the first set that fits `mediaKind` is used, then the
    /// chosen set, then the first set.
    public static func resolveSelection(
        in sets: [ExportSet],
        selectedID: UUID?,
        mediaKind: ExportMediaKind,
        keepsUnmatchedChoice: Bool
    ) -> ExportSet? {
        let chosen = selectedID.flatMap { id in sets.first { $0.id == id } }
        if let chosen, keepsUnmatchedChoice || chosen.supports(mediaKind) {
            return chosen
        }
        return Self.sets(sets, matching: mediaKind).first ?? chosen ?? sets.first
    }
}

/// Per-job lifecycle state used to compute shared progress across an export group.
public enum ExportJobProgressState: String, Codable, Equatable, Sendable {
    case waiting
    case rendering
    case done
    case failed
    case cancelled
}

/// Shared progress summary for a grouped set of export jobs.
public struct ExportGroupSummary: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let totalCount: Int
    public let completedCount: Int
    public let failedCount: Int
    public let cancelledCount: Int
    public let renderingCount: Int
    public let waitingCount: Int
    public let fraction: Double
    public let isFinished: Bool
    public let statusText: String

    public init(
        id: UUID,
        name: String,
        totalCount: Int,
        completedCount: Int,
        failedCount: Int,
        cancelledCount: Int,
        renderingCount: Int,
        waitingCount: Int,
        fraction: Double,
        isFinished: Bool,
        statusText: String
    ) {
        self.id = id
        self.name = name
        self.totalCount = totalCount
        self.completedCount = completedCount
        self.failedCount = failedCount
        self.cancelledCount = cancelledCount
        self.renderingCount = renderingCount
        self.waitingCount = waitingCount
        self.fraction = fraction
        self.isFinished = isFinished
        self.statusText = statusText
    }

    public static func summarize(
        id: UUID,
        name: String,
        items: [(state: ExportJobProgressState, fraction: Double)]
    ) -> ExportGroupSummary {
        var completed = 0
        var failed = 0
        var cancelled = 0
        var rendering = 0
        var waiting = 0
        var progressTotal = 0.0

        for item in items {
            switch item.state {
            case .waiting:
                waiting += 1
            case .rendering:
                rendering += 1
                let clamped = item.fraction.isFinite ? min(1, max(0, item.fraction)) : 0
                progressTotal += clamped
            case .done:
                completed += 1
                progressTotal += 1
            case .failed:
                failed += 1
                progressTotal += 1
            case .cancelled:
                cancelled += 1
                progressTotal += 1
            }
        }

        let total = items.count
        let fraction = total > 0 ? min(1, max(0, progressTotal / Double(total))) : 0
        let isFinished = total > 0 && rendering == 0 && waiting == 0
        let statusText: String
        if total == 0 {
            statusText = "Empty"
        } else if isFinished {
            if failed == 0 && cancelled == 0 {
                statusText = "\(completed) of \(total) done"
            } else {
                var parts: [String] = []
                if completed > 0 { parts.append("\(completed) done") }
                if failed > 0 { parts.append("\(failed) failed") }
                if cancelled > 0 { parts.append("\(cancelled) cancelled") }
                statusText = parts.joined(separator: " · ")
            }
        } else {
            var parts = ["\(completed) of \(total) done"]
            if failed > 0 { parts.append("\(failed) failed") }
            if cancelled > 0 { parts.append("\(cancelled) cancelled") }
            statusText = parts.joined(separator: " · ")
        }

        return ExportGroupSummary(
            id: id,
            name: name,
            totalCount: total,
            completedCount: completed,
            failedCount: failed,
            cancelledCount: cancelled,
            renderingCount: rendering,
            waitingCount: waiting,
            fraction: fraction,
            isFinished: isFinished,
            statusText: statusText
        )
    }
}

/// Persistent store for user-defined named `ExportSet` entries at `<directory>/sets.json`.
///
/// Mirrors `SettingsStore`: short in-memory reads use `OSAllocatedUnfairLock`, while disk reads
/// and atomic writes are serialized by `writeLock` and never run under the unfair lock.
public final class ExportSetStore: Sendable {
    public static let currentVersion = 1
    public static let maximumFileBytes = 1024 * 1024

    /// Lossless JSON AST used to preserve v1 export sets referencing presets introduced by newer
    /// minor versions of Lutty without clobbering them on subsequent saves or removals.
    private enum RawJSONValue: Codable, Equatable, Sendable {
        case bool(Bool)
        case int(Int)
        case double(Double)
        case string(String)
        case array([RawJSONValue])
        case object([String: RawJSONValue])
        case null

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self = .null
                return
            }
            if let value = try? container.decode(Bool.self) {
                self = .bool(value)
                return
            }
            if let value = try? container.decode(Int.self) {
                self = .int(value)
                return
            }
            if let value = try? container.decode(Double.self) {
                self = .double(value)
                return
            }
            if let value = try? container.decode(String.self) {
                self = .string(value)
                return
            }
            if let value = try? container.decode([RawJSONValue].self) {
                self = .array(value)
                return
            }
            if let value = try? container.decode([String: RawJSONValue].self) {
                self = .object(value)
                return
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value in export sets."
            )
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .bool(let value): try container.encode(value)
            case .int(let value): try container.encode(value)
            case .double(let value): try container.encode(value)
            case .string(let value): try container.encode(value)
            case .array(let value): try container.encode(value)
            case .object(let value): try container.encode(value)
            case .null: try container.encodeNil()
            }
        }
    }

    private struct DiskDocument: Codable {
        var version: Int
        var sets: [RawJSONValue]

        init(version: Int = ExportSetStore.currentVersion, sets: [RawJSONValue] = []) {
            self.version = version
            self.sets = sets
        }

        private enum CodingKeys: String, CodingKey {
            case version, sets
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            guard (1...ExportSetStore.currentVersion).contains(version) else {
                sets = []
                return
            }
            sets = try container.decodeIfPresent([RawJSONValue].self, forKey: .sets) ?? []
        }
    }

    private struct PreservedUnknownSet {
        let id: UUID
        let name: String
        let normalizedName: String
        let raw: RawJSONValue
    }

    private struct State {
        var userSets: [ExportSet] = []
        var preservedUnknownSets: [PreservedUnknownSet] = []
        var loadError: String? = nil
        var fileIdentity: FileStatIdentity? = nil
    }

    public let directory: URL
    public var fileURL: URL { directory.appending(path: "sets.json") }
    private var lockFileURL: URL { directory.appending(path: ".\(fileURL.lastPathComponent).lock") }
    private let state: OSAllocatedUnfairLock<State>
    // Permitted lock for serializing blocking disk read/write transactions outside `state`.
    private let writeLock = NSLock()

    public init(directory: URL) {
        self.directory = directory
        let initial = Self.loadInitialState(from: directory.appending(path: "sets.json"))
        self.state = OSAllocatedUnfairLock(initialState: initial)
    }

    private static let storeCache = OSAllocatedUnfairLock<[String: ExportSetStore]>(initialState: [:])
    private static let storeCacheLimit = 64

    /// Process-wide export sets store, honoring `LUTTY_EXPORT_SETS_DIR` when set and caching
    /// one instance per normalized directory path while re-stat'ing `(mtime, inode, size)` to detect cross-process edits.
    public static var shared: ExportSetStore {
        if let override = ProcessInfo.processInfo.environment["LUTTY_EXPORT_SETS_DIR"], !override.isEmpty {
            let url = URL(fileURLWithPath: override, isDirectory: true).standardizedFileURL
            let cacheKey = url.path
            if let cached = storeCache.withLock({ $0[cacheKey] }) {
                cached.refreshIfChangedOnDisk()
                return cached
            }
            let created = ExportSetStore(directory: url)
            let store = storeCache.withLock { cache -> ExportSetStore in
                if let existing = cache[cacheKey] {
                    return existing
                }
                if cache.count >= storeCacheLimit {
                    cache.removeAll(keepingCapacity: true)
                }
                cache[cacheKey] = created
                return created
            }
            if store !== created {
                store.refreshIfChangedOnDisk()
            }
            return store
        }
        sharedDefault.refreshIfChangedOnDisk()
        return sharedDefault
    }

    private static let sharedDefault = ExportSetStore(
        directory: URL.applicationSupportDirectory.appending(path: "Lutty/ExportSets", directoryHint: .isDirectory)
    )

    /// Non-nil when the on-disk `sets.json` could not be loaded safely. Writes are refused until resolved.
    public var loadError: String? {
        state.withLock(\.loadError)
    }

    /// Throws `LuttyError.message` if the store failed to load an existing `sets.json`.
    public func checkReadable() throws {
        if let error = state.withLock(\.loadError) {
            throw LuttyError.message(error)
        }
    }

    /// Reloads state from disk (e.g. if another process updated `sets.json`).
    public func reload() throws {
        try writeLock.withLock {
            do {
                let loaded = try readDiskStateWithOptionalLock()
                state.withLock { $0 = loaded }
            } catch {
                let message = (error as? LuttyError)?.localizedDescription
                    ?? "Could not read export sets file at \(fileURL.path): \(error.localizedDescription)"
                let identity = FileStatIdentity.stat(at: fileURL)
                state.withLock { $0 = State(loadError: message, fileIdentity: identity) }
                throw error
            }
        }
    }

    private func refreshIfChangedOnDisk() {
        let cachedIdentity = state.withLock(\.fileIdentity)
        let diskIdentity = FileStatIdentity.stat(at: fileURL)
        guard diskIdentity != cachedIdentity else { return }
        try? reload()
    }

    /// Returns built-in sets followed by deterministically sorted user sets.
    public func allSets() -> [ExportSet] {
        ExportSet.builtIn + userSets()
    }

    /// Returns user-defined sets sorted deterministically by name then ID.
    public func userSets() -> [ExportSet] {
        state.withLock(\.userSets)
    }

    /// Case-insensitive trimmed lookup across user sets first, then built-in sets.
    public func set(named name: String) -> ExportSet? {
        let key = Self.normalizedName(name)
        guard !key.isEmpty else { return nil }
        if let user = state.withLock({ $0.userSets.first { Self.normalizedName($0.name) == key } }) {
            return user
        }
        return ExportSet.builtIn.first { Self.normalizedName($0.name) == key }
    }

    /// Lookup by stable UUID across user sets and built-in sets.
    public func set(id: UUID) -> ExportSet? {
        if let user = state.withLock({ $0.userSets.first { $0.id == id } }) {
            return user
        }
        return ExportSet.builtIn.first { $0.id == id }
    }

    /// Validates and saves a custom export set, replacing any existing user set with the same ID
    /// or case-insensitive name. Refuses to overwrite a built-in set.
    @discardableResult
    public func save(_ set: ExportSet) throws -> ExportSet {
        var candidate = try set.validated()
        candidate.isBuiltIn = false
        let key = Self.normalizedName(candidate.name)
        if let builtIn = ExportSet.builtIn.first(where: { $0.id == candidate.id || Self.normalizedName($0.name) == key }) {
            throw LuttyError.message("'\(builtIn.name)' is a built-in export set. Save it under a custom name instead.")
        }
        return try withLockedTransaction { snapshot in
            if let conflict = snapshot.preservedUnknownSets.first(where: { $0.id == candidate.id || $0.normalizedName == key }) {
                throw LuttyError.message("Export set '\(conflict.name)' requires a newer version of Lutty and cannot be overwritten.")
            }
            var next = snapshot.userSets
            if let indexByID = next.firstIndex(where: { $0.id == candidate.id }) {
                if let conflict = next.firstIndex(where: { $0.id != candidate.id && Self.normalizedName($0.name) == key }) {
                    throw LuttyError.message("An export set named '\(next[conflict].name)' already exists.")
                }
                next[indexByID] = candidate
            } else if let indexByName = next.firstIndex(where: { Self.normalizedName($0.name) == key }) {
                candidate.id = next[indexByName].id
                next[indexByName] = candidate
            } else {
                next.append(candidate)
            }
            let sorted = Self.sortUserSets(next)
            try writeDocument(sets: sorted, preservedUnknownSets: snapshot.preservedUnknownSets)
            var updated = snapshot
            updated.userSets = sorted
            return (candidate, updated)
        }
    }

    /// Removes a user export set by ID. Throws if the ID refers to a built-in set or if the store is unreadable.
    @discardableResult
    public func remove(id: UUID) throws -> ExportSet? {
        if let builtIn = ExportSet.builtIn.first(where: { $0.id == id }) {
            throw LuttyError.message("'\(builtIn.name)' is a built-in export set and cannot be removed.")
        }
        return try withLockedTransaction { snapshot in
            guard let index = snapshot.userSets.firstIndex(where: { $0.id == id }) else {
                return (nil, nil)
            }
            var next = snapshot.userSets
            let removed = next.remove(at: index)
            try writeDocument(sets: next, preservedUnknownSets: snapshot.preservedUnknownSets)
            var updated = snapshot
            updated.userSets = next
            return (removed, updated)
        }
    }

    /// Removes a user export set by case-insensitive trimmed name. Throws if built-in or not found.
    @discardableResult
    public func remove(named name: String) throws -> ExportSet? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = Self.normalizedName(trimmed)
        if let builtIn = ExportSet.builtIn.first(where: { Self.normalizedName($0.name) == key }) {
            throw LuttyError.message("'\(builtIn.name)' is a built-in export set and cannot be removed.")
        }
        return try withLockedTransaction { snapshot in
            guard !key.isEmpty, let index = snapshot.userSets.firstIndex(where: { Self.normalizedName($0.name) == key }) else {
                throw LuttyError.message("Unknown export set '\(trimmed)'.")
            }
            var next = snapshot.userSets
            let removed = next.remove(at: index)
            try writeDocument(sets: next, preservedUnknownSets: snapshot.preservedUnknownSets)
            var updated = snapshot
            updated.userSets = next
            return (removed, updated)
        }
    }

    // MARK: - Disk I/O (always called under `writeLock` and outside `state` lock)

    private func withLockedTransaction<T>(_ body: (State) throws -> (T, State?)) throws -> T {
        try writeLock.withLock {
            let preSnapshot = state.withLock { $0 }
            if let loadError = preSnapshot.loadError,
               FileStatIdentity.stat(at: fileURL) == preSnapshot.fileIdentity {
                throw LuttyError.message(loadError)
            }
            let lockResult: Result<T, Error>
            do {
                lockResult = try POSIXFileLock.withExclusiveLock(at: lockFileURL, timeout: .seconds(5)) {
                    Result {
                        let current = try refreshStateLocked()
                        if let loadError = current.loadError {
                            throw LuttyError.message(loadError)
                        }
                        let (result, nextState) = try body(current)
                        if var committed = nextState {
                            committed.fileIdentity = FileStatIdentity.stat(at: fileURL)
                            let finalState = committed
                            state.withLock { $0 = finalState }
                        }
                        return result
                    }
                }
            } catch let error as POSIXError {
                throw LuttyError.message("Could not lock export sets store at \(directory.path): \(error.localizedDescription)")
            }
            return try lockResult.get()
        }
    }

    private func refreshStateLocked() throws -> State {
        let cached = state.withLock { $0 }
        let diskIdentity = FileStatIdentity.stat(at: fileURL)
        if diskIdentity == cached.fileIdentity {
            return cached
        }
        do {
            let reloaded = try Self.readDiskState(from: fileURL)
            state.withLock { $0 = reloaded }
            return reloaded
        } catch {
            let message = (error as? LuttyError)?.localizedDescription
                ?? "Could not read export sets file at \(fileURL.path): \(error.localizedDescription)"
            state.withLock { $0 = State(loadError: message, fileIdentity: diskIdentity) }
            throw error
        }
    }

    private func readDiskStateWithOptionalLock() throws -> State {
        guard let dirStat = FileStatIdentity.stat(at: directory),
              (dirStat.mode & S_IFMT) == S_IFDIR,
              FileStatIdentity.stat(at: fileURL) != nil || FileStatIdentity.stat(at: lockFileURL) != nil else {
            return try Self.readDiskState(from: fileURL)
        }
        let readResult: Result<State, Error>
        do {
            readResult = try POSIXFileLock.withExclusiveLock(
                at: lockFileURL,
                createParentDirectory: false,
                timeout: .seconds(5)
            ) {
                Result { try Self.readDiskState(from: fileURL) }
            }
        } catch is POSIXError {
            return try Self.readDiskState(from: fileURL)
        }
        return try readResult.get()
    }

    private func writeDocument(sets: [ExportSet], preservedUnknownSets: [PreservedUnknownSet]) throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let serializedSets: [RawJSONValue] = try sets.map { set in
            let encoded = try encoder.encode(set)
            return try decoder.decode(RawJSONValue.self, from: encoded)
        }
        let document = DiskDocument(version: Self.currentVersion, sets: serializedSets + preservedUnknownSets.map(\.raw))
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(document)
        try data.write(to: fileURL, options: .atomic)
    }

    private static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func sortUserSets(_ sets: [ExportSet]) -> [ExportSet] {
        sets.sorted { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            return order == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : order == .orderedAscending
        }
    }

    private static func loadInitialState(from url: URL) -> State {
        let identity = FileStatIdentity.stat(at: url)
        do {
            return try readDiskState(from: url)
        } catch let error as LuttyError {
            return State(loadError: error.localizedDescription, fileIdentity: identity)
        } catch {
            return State(
                loadError: "Could not read export sets file at \(url.path): \(error.localizedDescription)",
                fileIdentity: identity
            )
        }
    }

    private static func readDiskState(from url: URL) throws -> State {
        let identity = FileStatIdentity.stat(at: url)
        let data: Data
        do {
            data = try BoundedInput.readRegularFile(
                url,
                limit: maximumFileBytes,
                limitMessage: "The export sets file exceeds the 1 MiB limit."
            )
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return State(fileIdentity: nil)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return State(fileIdentity: nil)
        } catch let error as BoundedInput.Invalid {
            throw LuttyError.message(error.message)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain {
            let reason = String(cString: strerror(Int32(error.code)))
            throw LuttyError.message("Could not read export sets file at \(url.path): \(reason).")
        }
        let document: DiskDocument
        do {
            document = try JSONDecoder().decode(DiskDocument.self, from: data)
        } catch {
            throw LuttyError.message("Invalid export sets JSON at \(url.path): \(error.localizedDescription)")
        }
        if document.version > currentVersion {
            throw LuttyError.message("The export sets file (version \(document.version)) requires a newer version of Lutty.")
        }
        guard document.version >= 1 else {
            throw LuttyError.message("Unsupported export sets file version \(document.version).")
        }
        var loaded: [ExportSet] = []
        var preservedUnknown: [PreservedUnknownSet] = []
        var seenNames: Set<String> = Set(ExportSet.builtIn.map { normalizedName($0.name) })
        var seenIDs: Set<UUID> = Set(ExportSet.builtIn.map(\.id))
        let entryEncoder = JSONEncoder()
        let entryDecoder = JSONDecoder()
        for (index, rawEntry) in document.sets.enumerated() {
            let decoded: ExportSet
            do {
                let entryData = try entryEncoder.encode(rawEntry)
                decoded = try entryDecoder.decode(ExportSet.self, from: entryData)
            } catch {
                throw LuttyError.message("Invalid export set entry at index \(index) in \(url.path): \(error.localizedDescription)")
            }
            let validated: (set: ExportSet, hasUnknownPreset: Bool)
            do {
                validated = try decoded.validatedStructurePreservingUnknownPresets()
            } catch let error as LuttyError {
                throw LuttyError.message("Invalid export set entry '\(decoded.name)' in \(url.path): \(error.localizedDescription)")
            }
            let key = normalizedName(validated.set.name)
            guard !seenNames.contains(key), !seenIDs.contains(validated.set.id) else {
                throw LuttyError.message("Duplicate or conflicting export set '\(validated.set.name)' in \(url.path).")
            }
            seenNames.insert(key)
            seenIDs.insert(validated.set.id)
            if validated.hasUnknownPreset {
                preservedUnknown.append(PreservedUnknownSet(
                    id: validated.set.id,
                    name: validated.set.name,
                    normalizedName: key,
                    raw: rawEntry
                ))
            } else {
                var valid = validated.set
                valid.isBuiltIn = false
                loaded.append(valid)
            }
        }
        return State(
            userSets: sortUserSets(loaded),
            preservedUnknownSets: preservedUnknown,
            loadError: nil,
            fileIdentity: identity
        )
    }
}
