import Darwin
import Foundation
import os

/// A user-saved custom export preset persisted in `ExportPresets.json`.
public struct UserExportPreset: Codable, Equatable, Hashable, Identifiable, Sendable {
    public static let idPrefix = "user:"
    public static let maxNameLength = 80
    public static let maxIDLength = 80
    public static let validAspects: Set<String> = ["keep", "set"]

    public var id: String
    public var name: String
    public var mediaKind: ExportMediaKind
    public var basePreset: String
    public var aspect: String
    public var includeLocation: Bool
    public var includeMetadata: Bool
    public var settings: [String: String]
    public var createdAt: Date?
    public var updatedAt: Date?

    public init(
        id: String = "",
        name: String,
        mediaKind: ExportMediaKind,
        basePreset: String,
        aspect: String = "set",
        includeLocation: Bool = false,
        includeMetadata: Bool = true,
        settings: [String: String] = [:],
        createdAt: Date? = nil,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.mediaKind = mediaKind
        self.basePreset = basePreset
        self.aspect = aspect
        self.includeLocation = includeLocation
        self.includeMetadata = includeMetadata
        self.settings = settings
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, mediaKind, basePreset, aspect, includeLocation, includeMetadata, settings, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        mediaKind = try container.decode(ExportMediaKind.self, forKey: .mediaKind)
        basePreset = try container.decode(String.self, forKey: .basePreset)
        aspect = try container.decodeIfPresent(String.self, forKey: .aspect) ?? "set"
        includeLocation = try container.decodeIfPresent(Bool.self, forKey: .includeLocation) ?? false
        includeMetadata = try container.decodeIfPresent(Bool.self, forKey: .includeMetadata) ?? true
        settings = try container.decodeIfPresent([String: String].self, forKey: .settings) ?? [:]
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
    }

    /// Generates an ASCII lowercase `[a-z0-9-]` slug suitable for a `user:<slug>` identifier.
    public static func slug(for name: String) -> String {
        let folded = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        var result = ""
        var previousHyphen = true
        for scalar in folded.unicodeScalars {
            let value = scalar.value
            let isASCIIAlnum = (48...57).contains(value) || (97...122).contains(value)
            if isASCIIAlnum {
                result.unicodeScalars.append(scalar)
                previousHyphen = false
            } else if !previousHyphen {
                result.append("-")
                previousHyphen = true
            }
        }
        while result.hasSuffix("-") {
            result.removeLast()
        }
        if result.isEmpty {
            result = "preset"
        }
        let maxSlugChars = maxIDLength - idPrefix.count
        if result.count > maxSlugChars {
            result = String(result.prefix(maxSlugChars))
            while result.hasSuffix("-") {
                result.removeLast()
            }
            if result.isEmpty {
                result = "preset"
            }
        }
        return result
    }

    /// Validates an explicit `user:<slug>` identifier.
    public static func isValidID(_ id: String) -> Bool {
        guard id.hasPrefix(idPrefix), id.count <= maxIDLength else { return false }
        let slug = id.dropFirst(idPrefix.count)
        guard !slug.isEmpty, !slug.hasPrefix("-"), !slug.hasSuffix("-") else { return false }
        return slug.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (48...57).contains(v) || (97...122).contains(v) || v == 45
        }
    }

    /// Validates name, ID (when non-empty), base preset compatibility, aspect, and settings.
    public func validated(requireID: Bool = false) throws -> UserExportPreset {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw LuttyError.message("Export preset name cannot be empty.")
        }
        guard trimmedName.count <= Self.maxNameLength else {
            throw LuttyError.message("Export preset name must be \(Self.maxNameLength) characters or fewer.")
        }
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if requireID || !trimmedID.isEmpty {
            guard Self.isValidID(trimmedID) else {
                throw LuttyError.message("Invalid user export preset ID '\(trimmedID)'.")
            }
        }
        let trimmedBase = basePreset.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBase.isEmpty else {
            throw LuttyError.message("Base export preset cannot be empty.")
        }
        guard trimmedBase != "prototype" else {
            throw LuttyError.message("Preset 'prototype' cannot be used as a saved preset base.")
        }
        guard !trimmedBase.hasPrefix(Self.idPrefix) else {
            throw LuttyError.message("Saved export presets cannot chain to another user preset.")
        }
        guard let definition = ExportPresetCatalog.definition(for: trimmedBase) else {
            throw LuttyError.message("Unknown base export preset '\(trimmedBase)'.")
        }
        guard definition.supportedKinds.contains(mediaKind) else {
            throw LuttyError.message("Base preset '\(trimmedBase)' does not support \(mediaKind.title.lowercased()) exports.")
        }
        guard Self.validAspects.contains(aspect) else {
            throw LuttyError.message("Export aspect must be keep or set.")
        }
        try ProductionExport.validateSettings(settings, forPreset: trimmedBase, mediaKind: mediaKind)
        return UserExportPreset(
            id: trimmedID,
            name: trimmedName,
            mediaKind: mediaKind,
            basePreset: trimmedBase,
            aspect: aspect,
            includeLocation: includeLocation,
            includeMetadata: includeMetadata,
            settings: settings,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    /// Validates structural fields while tolerating unknown future built-in `basePreset` IDs on disk.
    fileprivate func validatedStructurePreservingUnknownBase() throws -> (preset: UserExportPreset, hasUnknownBase: Bool) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw LuttyError.message("Export preset name cannot be empty.")
        }
        guard trimmedName.count <= Self.maxNameLength else {
            throw LuttyError.message("Export preset name must be \(Self.maxNameLength) characters or fewer.")
        }
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidID(trimmedID) else {
            throw LuttyError.message("Invalid user export preset ID '\(trimmedID)'.")
        }
        let trimmedBase = basePreset.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBase.isEmpty else {
            throw LuttyError.message("Base export preset cannot be empty.")
        }
        guard trimmedBase != "prototype" else {
            throw LuttyError.message("Preset 'prototype' cannot be used as a saved preset base.")
        }
        guard !trimmedBase.hasPrefix(Self.idPrefix) else {
            throw LuttyError.message("Saved export presets cannot chain to another user preset.")
        }
        guard Self.validAspects.contains(aspect) else {
            throw LuttyError.message("Export aspect must be keep or set.")
        }
        let normalized = UserExportPreset(
            id: trimmedID,
            name: trimmedName,
            mediaKind: mediaKind,
            basePreset: trimmedBase,
            aspect: aspect,
            includeLocation: includeLocation,
            includeMetadata: includeMetadata,
            settings: settings,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
        guard let definition = ExportPresetCatalog.definition(for: trimmedBase) else {
            return (normalized, true)
        }
        guard definition.supportedKinds.contains(mediaKind) else {
            throw LuttyError.message("Base preset '\(trimmedBase)' does not support \(mediaKind.title.lowercased()) exports.")
        }
        try ProductionExport.validateSettings(settings, forPreset: trimmedBase, mediaKind: mediaKind)
        return (normalized, false)
    }
}

/// Persistent store for user-defined `UserExportPreset` entries at `ExportPresets.json`.
///
/// Mirrors `ExportSetStore`: short in-memory reads use `OSAllocatedUnfairLock`, while disk reads
/// and atomic writes are serialized by `writeLock` and never run under the unfair lock.
public final class UserExportPresetStore: Sendable {
    public static let currentVersion = 1
    public static let maximumFileBytes = 1024 * 1024

    /// Lossless JSON AST used to preserve v1 user presets referencing future built-in base presets.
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
                debugDescription: "Unsupported JSON value in export presets."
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
        var presets: [RawJSONValue]

        init(version: Int = UserExportPresetStore.currentVersion, presets: [RawJSONValue] = []) {
            self.version = version
            self.presets = presets
        }

        private enum CodingKeys: String, CodingKey {
            case version, presets
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            guard (1...UserExportPresetStore.currentVersion).contains(version) else {
                presets = []
                return
            }
            presets = try container.decodeIfPresent([RawJSONValue].self, forKey: .presets) ?? []
        }
    }

    private struct PreservedUnknownPreset {
        let id: String
        let name: String
        let normalizedName: String
        let raw: RawJSONValue
    }

    private struct State {
        var presets: [UserExportPreset] = []
        var preservedUnknownPresets: [PreservedUnknownPreset] = []
        var loadError: String? = nil
        var fileIdentity: FileStatIdentity? = nil
    }

    public let fileURL: URL
    public var directory: URL { fileURL.deletingLastPathComponent() }
    private var lockFileURL: URL { directory.appending(path: ".\(fileURL.lastPathComponent).lock") }
    private let state: OSAllocatedUnfairLock<State>
    // Serializes blocking disk reads and atomic writes outside `state`.
    private let writeLock = NSLock()

    public init(fileURL: URL) {
        self.fileURL = fileURL.standardizedFileURL
        let initial = Self.loadInitialState(from: self.fileURL)
        self.state = OSAllocatedUnfairLock(initialState: initial)
    }

    public convenience init(directory: URL) {
        self.init(fileURL: directory.appending(path: "ExportPresets.json"))
    }

    private static let storeCache = OSAllocatedUnfairLock<[String: UserExportPresetStore]>(initialState: [:])
    private static let storeCacheLimit = 64

    /// Process-wide store honoring `LUTTY_EXPORT_PRESETS_PATH` or `LUTTY_EXPORT_PRESETS_DIR` when set,
    /// re-stat'ing `(mtime, inode, size)` to detect cross-process edits.
    public static var shared: UserExportPresetStore {
        let env = ProcessInfo.processInfo.environment
        let overrideURL: URL?
        if let path = env["LUTTY_EXPORT_PRESETS_PATH"], !path.isEmpty {
            overrideURL = URL(fileURLWithPath: path).standardizedFileURL
        } else if let dir = env["LUTTY_EXPORT_PRESETS_DIR"], !dir.isEmpty {
            overrideURL = URL(fileURLWithPath: dir, isDirectory: true)
                .appending(path: "ExportPresets.json")
                .standardizedFileURL
        } else {
            overrideURL = nil
        }
        if let url = overrideURL {
            let cacheKey = url.path
            if let cached = storeCache.withLock({ $0[cacheKey] }) {
                cached.refreshIfChangedOnDisk()
                return cached
            }
            let created = UserExportPresetStore(fileURL: url)
            let store = storeCache.withLock { cache -> UserExportPresetStore in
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

    private static let sharedDefault = UserExportPresetStore(
        fileURL: URL.applicationSupportDirectory.appending(path: "Lutty/ExportPresets.json")
    )

    /// Non-nil when the on-disk `ExportPresets.json` could not be loaded safely. Writes are refused until resolved.
    public var loadError: String? {
        state.withLock(\.loadError)
    }

    /// Throws `LuttyError.message` if the store failed to load an existing `ExportPresets.json`.
    public func checkReadable() throws {
        if let error = state.withLock(\.loadError) {
            throw LuttyError.message(error)
        }
    }

    /// Reloads state from disk (e.g. if another process updated `ExportPresets.json`).
    public func reload() throws {
        try writeLock.withLock {
            do {
                let loaded = try readDiskStateWithOptionalLock()
                state.withLock { $0 = loaded }
            } catch {
                let message = (error as? LuttyError)?.localizedDescription
                    ?? "Could not read export presets file at \(fileURL.path): \(error.localizedDescription)"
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

    /// Returns user-saved presets sorted deterministically by name then ID, optionally filtered by media kind.
    public func allPresets(kind: ExportMediaKind? = nil) -> [UserExportPreset] {
        let all = state.withLock(\.presets)
        guard let kind else { return all }
        return all.filter { $0.mediaKind == kind }
    }

    /// Exact ID lookup (`"user:<slug>"`).
    public func preset(id: String) -> UserExportPreset? {
        state.withLock { $0.presets.first { $0.id == id } }
    }

    /// Case-insensitive trimmed lookup by display name.
    public func preset(named name: String) -> UserExportPreset? {
        let key = Self.normalizedName(name)
        guard !key.isEmpty else { return nil }
        return state.withLock { $0.presets.first { Self.normalizedName($0.name) == key } }
    }

    /// Looks up a user preset by ID first, then by case-insensitive trimmed name.
    public func preset(idOrName query: String) -> UserExportPreset? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let byID = preset(id: trimmed) { return byID }
        return preset(named: trimmed)
    }

    /// Validates and saves a user export preset, generating a unique `user:<slug>` ID when empty.
    @discardableResult
    public func save(_ preset: UserExportPreset) throws -> UserExportPreset {
        var candidate = try preset.validated(requireID: false)
        let key = Self.normalizedName(candidate.name)
        let now = Date()
        return try withLockedTransaction { snapshot in
            if let conflict = snapshot.preservedUnknownPresets.first(where: {
                (!candidate.id.isEmpty && $0.id == candidate.id) || $0.normalizedName == key
            }) {
                throw LuttyError.message("Export preset '\(conflict.name)' requires a newer version of Lutty and cannot be overwritten.")
            }
            var next = snapshot.presets
            if !candidate.id.isEmpty {
                if let indexByID = next.firstIndex(where: { $0.id == candidate.id }) {
                    if let conflict = next.firstIndex(where: { $0.id != candidate.id && Self.normalizedName($0.name) == key }) {
                        throw LuttyError.message("An export preset named '\(next[conflict].name)' already exists.")
                    }
                    candidate.createdAt = candidate.createdAt ?? next[indexByID].createdAt ?? now
                    candidate.updatedAt = now
                    next[indexByID] = candidate
                } else {
                    if let conflict = next.firstIndex(where: { Self.normalizedName($0.name) == key }) {
                        throw LuttyError.message("An export preset named '\(next[conflict].name)' already exists.")
                    }
                    candidate.createdAt = candidate.createdAt ?? now
                    candidate.updatedAt = now
                    next.append(candidate)
                }
            } else if let indexByName = next.firstIndex(where: { Self.normalizedName($0.name) == key }) {
                let existing = next[indexByName]
                guard existing.mediaKind == candidate.mediaKind else {
                    throw LuttyError.message("A \(existing.mediaKind.title.lowercased()) export preset named '\(existing.name)' already exists. Choose a different name.")
                }
                candidate.id = existing.id
                candidate.createdAt = candidate.createdAt ?? existing.createdAt ?? now
                candidate.updatedAt = now
                next[indexByName] = candidate
            } else {
                let existingIDs = Set(next.map(\.id)).union(snapshot.preservedUnknownPresets.map(\.id))
                candidate.id = Self.uniqueID(for: candidate.name, avoiding: existingIDs)
                candidate.createdAt = candidate.createdAt ?? now
                candidate.updatedAt = now
                next.append(candidate)
            }
            let sorted = Self.sortPresets(next)
            try writeDocument(presets: sorted, preservedUnknownPresets: snapshot.preservedUnknownPresets)
            var updated = snapshot
            updated.presets = sorted
            return (candidate, updated)
        }
    }

    /// Renames an existing user export preset while keeping its stable `user:<slug>` ID.
    @discardableResult
    public func rename(id: String, to newName: String) throws -> UserExportPreset {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LuttyError.message("Export preset name cannot be empty.")
        }
        guard trimmed.count <= UserExportPreset.maxNameLength else {
            throw LuttyError.message("Export preset name must be \(UserExportPreset.maxNameLength) characters or fewer.")
        }
        let key = Self.normalizedName(trimmed)
        let now = Date()
        return try withLockedTransaction { snapshot in
            if let conflict = snapshot.preservedUnknownPresets.first(where: { $0.id == id || $0.normalizedName == key }) {
                throw LuttyError.message("Export preset '\(conflict.name)' requires a newer version of Lutty and cannot be modified.")
            }
            var next = snapshot.presets
            guard let index = next.firstIndex(where: { $0.id == id }) else {
                throw LuttyError.message("Unknown export preset '\(id)'.")
            }
            if let conflict = next.firstIndex(where: { $0.id != id && Self.normalizedName($0.name) == key }) {
                throw LuttyError.message("An export preset named '\(next[conflict].name)' already exists.")
            }
            var updated = next[index]
            updated.name = trimmed
            updated.updatedAt = now
            next[index] = updated
            let sorted = Self.sortPresets(next)
            try writeDocument(presets: sorted, preservedUnknownPresets: snapshot.preservedUnknownPresets)
            var nextState = snapshot
            nextState.presets = sorted
            return (updated, nextState)
        }
    }

    /// Removes a user export preset by ID. Returns nil when not present; throws if the store is unreadable.
    @discardableResult
    public func remove(id: String) throws -> UserExportPreset? {
        return try withLockedTransaction { snapshot in
            guard let index = snapshot.presets.firstIndex(where: { $0.id == id }) else {
                return (nil, nil)
            }
            var next = snapshot.presets
            let removed = next.remove(at: index)
            try writeDocument(presets: next, preservedUnknownPresets: snapshot.preservedUnknownPresets)
            var updated = snapshot
            updated.presets = next
            return (removed, updated)
        }
    }

    /// Removes a user export preset by ID or case-insensitive trimmed name. Throws if not found or unreadable.
    @discardableResult
    public func remove(idOrName query: String) throws -> UserExportPreset? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = Self.normalizedName(trimmed)
        return try withLockedTransaction { snapshot in
            guard !trimmed.isEmpty else {
                throw LuttyError.message("Unknown export preset '\(trimmed)'.")
            }
            let index = snapshot.presets.firstIndex(where: { $0.id == trimmed })
                ?? snapshot.presets.firstIndex(where: { Self.normalizedName($0.name) == key })
            guard let index else {
                throw LuttyError.message("Unknown export preset '\(trimmed)'.")
            }
            var next = snapshot.presets
            let removed = next.remove(at: index)
            try writeDocument(presets: next, preservedUnknownPresets: snapshot.preservedUnknownPresets)
            var updated = snapshot
            updated.presets = next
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
            try Self.validateNotSymlink(at: directory, expectDirectory: true)
            try Self.validateNotSymlink(at: fileURL, expectDirectory: false)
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
                throw LuttyError.message("Could not lock export presets store at \(directory.path): \(error.localizedDescription)")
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
                ?? "Could not read export presets file at \(fileURL.path): \(error.localizedDescription)"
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

    private func writeDocument(
        presets: [UserExportPreset],
        preservedUnknownPresets: [PreservedUnknownPreset]
    ) throws {
        try Self.validateNotSymlink(at: directory, expectDirectory: true)
        try Self.validateNotSymlink(at: fileURL, expectDirectory: false)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = Self.makeEncoder()
        let decoder = Self.makeDecoder()
        let serializedPresets: [RawJSONValue] = try presets.map { preset in
            let encoded = try encoder.encode(preset)
            return try decoder.decode(RawJSONValue.self, from: encoded)
        }
        let document = DiskDocument(
            version: Self.currentVersion,
            presets: serializedPresets + preservedUnknownPresets.map(\.raw)
        )
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(document)
        guard data.count <= Self.maximumFileBytes else {
            throw LuttyError.message("The export presets file exceeds the 1 MiB limit.")
        }
        try Self.writePrivateAtomicFile(data, to: fileURL, in: directory)
    }

    private static func validateNotSymlink(at url: URL, expectDirectory: Bool) throws {
        var st = stat()
        if lstat(url.path, &st) != 0 {
            let code = errno
            if code == ENOENT { return }
            let reason = String(cString: strerror(code))
            throw LuttyError.message("Could not inspect export presets path \(url.path): \(reason).")
        }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            throw LuttyError.message("Refusing to access symbolic link at \(url.path).")
        }
        if expectDirectory {
            guard fileType == S_IFDIR else {
                throw LuttyError.message("Expected a directory at \(url.path).")
            }
        } else {
            guard fileType == S_IFREG else {
                throw LuttyError.message("Expected a regular file at \(url.path).")
            }
        }
    }

    private static func writePrivateAtomicFile(_ data: Data, to destination: URL, in directory: URL) throws {
        let tempURL = directory.appending(path: ".ExportPresets-\(UUID().uuidString).tmp")
        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            let reason = String(cString: strerror(errno))
            throw LuttyError.message("Could not create temporary export presets file: \(reason).")
        }
        var closed = false
        var published = false
        defer {
            if !closed { _ = close(fd) }
            if !published { _ = unlink(tempURL.path) }
        }
        if fchmod(fd, 0o600) != 0 {
            let reason = String(cString: strerror(errno))
            throw LuttyError.message("Could not set permissions on export presets file: \(reason).")
        }
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if count < 0 {
                    let code = errno
                    if code == EINTR { continue }
                    let reason = String(cString: strerror(code))
                    throw LuttyError.message("Could not write export presets file: \(reason).")
                }
                written += count
            }
        }
        if fsync(fd) != 0 {
            let code = errno
            if code != EINVAL && code != ENOTSUP {
                let reason = String(cString: strerror(code))
                throw LuttyError.message("Could not flush export presets file: \(reason).")
            }
        }
        if close(fd) != 0 {
            closed = true
            let reason = String(cString: strerror(errno))
            throw LuttyError.message("Could not close export presets file: \(reason).")
        }
        closed = true
        try validateNotSymlink(at: destination, expectDirectory: false)
        if Darwin.rename(tempURL.path, destination.path) != 0 {
            let reason = String(cString: strerror(errno))
            throw LuttyError.message("Could not publish export presets file: \(reason).")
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

    private static func uniqueID(for name: String, avoiding existing: Set<String>) -> String {
        let baseSlug = UserExportPreset.slug(for: name)
        let first = "\(UserExportPreset.idPrefix)\(baseSlug)"
        if !existing.contains(first) {
            return first
        }
        var suffix = 2
        while true {
            let tail = "-\(suffix)"
            let maxBase = UserExportPreset.maxIDLength - UserExportPreset.idPrefix.count - tail.count
            var prefix = String(baseSlug.prefix(max(1, maxBase)))
            while prefix.hasSuffix("-") {
                prefix.removeLast()
            }
            if prefix.isEmpty { prefix = "p" }
            let candidate = "\(UserExportPreset.idPrefix)\(prefix)\(tail)"
            if !existing.contains(candidate) {
                return candidate
            }
            suffix += 1
        }
    }

    private static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func sortPresets(_ presets: [UserExportPreset]) -> [UserExportPreset] {
        presets.sorted { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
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
                loadError: "Could not read export presets file at \(url.path): \(error.localizedDescription)",
                fileIdentity: identity
            )
        }
    }

    private static func readDiskState(from url: URL) throws -> State {
        try validateNotSymlink(at: url.deletingLastPathComponent(), expectDirectory: true)
        try validateNotSymlink(at: url, expectDirectory: false)
        let identity = FileStatIdentity.stat(at: url)
        let data: Data
        do {
            data = try BoundedInput.readRegularFile(
                url,
                limit: maximumFileBytes,
                limitMessage: "The export presets file exceeds the 1 MiB limit."
            )
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return State(fileIdentity: nil)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return State(fileIdentity: nil)
        } catch let error as BoundedInput.Invalid {
            throw LuttyError.message(error.message)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain {
            let reason = String(cString: strerror(Int32(error.code)))
            throw LuttyError.message("Could not read export presets file at \(url.path): \(reason).")
        }
        let document: DiskDocument
        do {
            document = try makeDecoder().decode(DiskDocument.self, from: data)
        } catch {
            throw LuttyError.message("Invalid export presets JSON at \(url.path): \(error.localizedDescription)")
        }
        if document.version > currentVersion {
            throw LuttyError.message("The export presets file (version \(document.version)) requires a newer version of Lutty.")
        }
        guard document.version >= 1 else {
            throw LuttyError.message("Unsupported export presets file version \(document.version).")
        }
        var loaded: [UserExportPreset] = []
        var preservedUnknown: [PreservedUnknownPreset] = []
        var seenNames: Set<String> = []
        var seenIDs: Set<String> = []
        let entryEncoder = makeEncoder()
        let entryDecoder = makeDecoder()
        for (index, rawEntry) in document.presets.enumerated() {
            let decoded: UserExportPreset
            do {
                let entryData = try entryEncoder.encode(rawEntry)
                decoded = try entryDecoder.decode(UserExportPreset.self, from: entryData)
            } catch {
                throw LuttyError.message("Invalid export preset entry at index \(index) in \(url.path): \(error.localizedDescription)")
            }
            let validated: (preset: UserExportPreset, hasUnknownBase: Bool)
            do {
                validated = try decoded.validatedStructurePreservingUnknownBase()
            } catch let error as LuttyError {
                throw LuttyError.message("Invalid export preset entry '\(decoded.name)' in \(url.path): \(error.localizedDescription)")
            }
            let key = normalizedName(validated.preset.name)
            guard !seenNames.contains(key), !seenIDs.contains(validated.preset.id) else {
                throw LuttyError.message("Duplicate or conflicting export preset '\(validated.preset.name)' in \(url.path).")
            }
            seenNames.insert(key)
            seenIDs.insert(validated.preset.id)
            if validated.hasUnknownBase {
                preservedUnknown.append(PreservedUnknownPreset(
                    id: validated.preset.id,
                    name: validated.preset.name,
                    normalizedName: key,
                    raw: rawEntry
                ))
            } else {
                loaded.append(validated.preset)
            }
        }
        return State(
            presets: sortPresets(loaded),
            preservedUnknownPresets: preservedUnknown,
            loadError: nil,
            fileIdentity: identity
        )
    }
}
