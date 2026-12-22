import Darwin
import Foundation
import LuttyFoundation
import os

/// One setting change proposed or applied by an import.
public struct SettingsImportChange: Equatable, Codable, Sendable {
    public let key: String
    public let oldValue: SettingValue
    public let newValue: SettingValue

    public init(key: String, oldValue: SettingValue, newValue: SettingValue) {
        self.key = key
        self.oldValue = oldValue
        self.newValue = newValue
    }
}

/// Validated diff computed from a JSON settings export before applying it.
public struct SettingsImportPlan: Equatable, Sendable {
    public let version: Int
    public let changes: [SettingsImportChange]
    public let unchangedCount: Int
    public let unknownKeys: [String]
    internal let validatedEntries: [String: SettingValue]

    internal init(
        version: Int,
        changes: [SettingsImportChange],
        unchangedCount: Int,
        unknownKeys: [String],
        validatedEntries: [String: SettingValue]
    ) {
        self.version = version
        self.changes = changes
        self.unchangedCount = unchangedCount
        self.unknownKeys = unknownKeys
        self.validatedEntries = validatedEntries
    }
}

/// Overrides-only persistent store for `SettingsRegistry` entries.
///
/// Only values that differ from a descriptor's default are written to `<directory>/overrides.json`,
/// so future releases can evolve defaults for untouched settings. All disk I/O runs outside the
/// internal `OSAllocatedUnfairLock` and is serialized by `writeLock`.
public final class SettingsStore: Sendable {
    public static let currentVersion = 2
    public static let maximumFileBytes = 1024 * 1024

    /// Lossless JSON AST used to decode on-disk and imported `overrides` dictionaries so unknown
    /// keys written by newer releases (including structured objects/arrays) survive intact.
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
                debugDescription: "Unsupported JSON value in settings overrides."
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

        init(_ settingValue: SettingValue) {
            switch settingValue {
            case .bool(let value): self = .bool(value)
            case .int(let value): self = .int(value)
            case .double(let value): self = .double(value)
            case .string(let value): self = .string(value)
            case .stringList(let values): self = .array(values.map(RawJSONValue.string))
            case .null: self = .null
            }
        }

        func toSettingValue() -> SettingValue? {
            switch self {
            case .bool(let value): return .bool(value)
            case .int(let value): return .int(value)
            case .double(let value): return .double(value)
            case .string(let value): return .string(value)
            case .null: return .null
            case .array(let items):
                var strings: [String] = []
                strings.reserveCapacity(items.count)
                for item in items {
                    guard case .string(let text) = item else { return nil }
                    strings.append(text)
                }
                return .stringList(strings)
            case .object:
                return nil
            }
        }
    }

    private struct DiskDocument: Codable {
        var version: Int
        var overrides: [String: RawJSONValue]
        var migratedLegacyDefaults: Bool?

        init(version: Int = SettingsStore.currentVersion,
             overrides: [String: RawJSONValue] = [:],
             migratedLegacyDefaults: Bool? = nil) {
            self.version = version
            self.overrides = overrides
            self.migratedLegacyDefaults = migratedLegacyDefaults
        }

        private enum CodingKeys: String, CodingKey {
            case version, overrides, migratedLegacyDefaults
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            guard (1...SettingsStore.currentVersion).contains(version) else {
                overrides = [:]
                migratedLegacyDefaults = nil
                return
            }
            overrides = try container.decodeIfPresent([String: RawJSONValue].self, forKey: .overrides) ?? [:]
            migratedLegacyDefaults = try container.decodeIfPresent(Bool.self, forKey: .migratedLegacyDefaults)
        }
    }

    private struct ExportDocument: Codable {
        let version: Int
        let overrides: [String: SettingValue]
    }

    private struct State {
        var overrides: [String: SettingValue] = [:]
        var preservedUnknownOverrides: [String: RawJSONValue] = [:]
        var migratedLegacyDefaults: Bool = false
        var loadError: String? = nil
        var fileIdentity: FileStatIdentity? = nil
    }

    public let directory: URL
    public var fileURL: URL { directory.appending(path: "overrides.json") }
    private var lockFileURL: URL { directory.appending(path: ".\(fileURL.lastPathComponent).lock") }
    private let state: OSAllocatedUnfairLock<State>
    // Permitted lock for serializing blocking disk read/write transactions outside `state`.
    private let writeLock = NSLock()

    public init(directory: URL) {
        self.directory = directory
        let initial = Self.loadInitialState(from: directory.appending(path: "overrides.json"))
        self.state = OSAllocatedUnfairLock(initialState: initial)
    }

    private static let storeCache = OSAllocatedUnfairLock<[String: SettingsStore]>(initialState: [:])
    private static let storeCacheLimit = 64

    /// Process-wide settings store, honoring `LUTTY_SETTINGS_DIR` when set and caching one instance
    /// per normalized directory path while re-stat'ing `(mtime, inode, size)` to detect cross-process edits.
    public static var shared: SettingsStore {
        if let override = ProcessInfo.processInfo.environment["LUTTY_SETTINGS_DIR"], !override.isEmpty {
            let url = URL(fileURLWithPath: override, isDirectory: true).standardizedFileURL
            let cacheKey = url.path
            if let cached = storeCache.withLock({ $0[cacheKey] }) {
                cached.refreshIfChangedOnDisk()
                return cached
            }
            let created = SettingsStore(directory: url)
            let store = storeCache.withLock { cache -> SettingsStore in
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

    private static let sharedDefault = SettingsStore(
        directory: URL.applicationSupportDirectory.appending(path: "Lutty/Settings", directoryHint: .isDirectory)
    )

    /// Non-nil when the on-disk `overrides.json` could not be loaded safely (e.g. corrupt JSON,
    /// oversized file, non-regular file, or unsupported/future version). Writes are refused until resolved.
    /// It is written for the person: what is wrong, what Lutty does meanwhile and how to fix it.
    public var loadError: String? {
        state.withLock(\.loadError)
    }

    /// Throws `LuttyError.message` if the store failed to load an existing `overrides.json`.
    public func checkReadable() throws {
        if let error = state.withLock(\.loadError) {
            throw LuttyError.message(error)
        }
    }

    /// Reloads state from disk (e.g. if another process updated `overrides.json`).
    public func reload() throws {
        try writeLock.withLock {
            do {
                let loaded = try readDiskStateWithOptionalLock()
                state.withLock { $0 = loaded }
            } catch {
                let message = Self.loadProblem(error)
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

    public var hasMigratedLegacyDefaults: Bool {
        state.withLock(\.migratedLegacyDefaults)
    }

    public func value(for key: String) -> SettingValue? {
        guard let descriptor = SettingsRegistry.descriptor(for: key) else { return nil }
        return state.withLock { $0.overrides[key] } ?? descriptor.defaultValue
    }

    public func bool(for key: String) -> Bool {
        guard let value = value(for: key)?.boolValue else {
            return SettingsRegistry.descriptor(for: key)?.defaultValue.boolValue ?? false
        }
        return value
    }

    public func int(for key: String) -> Int {
        guard let value = value(for: key)?.intValue else {
            return SettingsRegistry.descriptor(for: key)?.defaultValue.intValue ?? 0
        }
        return value
    }

    public func double(for key: String) -> Double {
        guard let value = value(for: key)?.doubleValue else {
            return SettingsRegistry.descriptor(for: key)?.defaultValue.doubleValue ?? 0
        }
        return value
    }

    public func string(for key: String) -> String? {
        value(for: key)?.stringValue
    }

    public func optionalString(for key: String) -> String? {
        value(for: key)?.optionalStringValue
    }

    public func stringList(for key: String) -> [String] {
        value(for: key)?.stringListValue
            ?? SettingsRegistry.descriptor(for: key)?.defaultValue.stringListValue
            ?? []
    }

    public func isOverridden(_ key: String) -> Bool {
        state.withLock { $0.overrides[key] != nil }
    }

    public func allOverrides() -> [String: SettingValue] {
        state.withLock(\.overrides)
    }

    /// Sets `value` for `key` after validation. Removes the key from overrides when it equals the default.
    @discardableResult
    public func set(_ value: SettingValue, for key: String) throws -> (old: SettingValue, new: SettingValue, changed: Bool) {
        guard let descriptor = SettingsRegistry.descriptor(for: key) else {
            throw LuttyError.message("Unknown setting '\(key)'.")
        }
        let validated = try descriptor.validate(value)
        return try withLockedTransaction { snapshot in
            let old = snapshot.overrides[key] ?? descriptor.defaultValue
            var nextOverrides = snapshot.overrides
            if validated == descriptor.defaultValue {
                nextOverrides.removeValue(forKey: key)
            } else {
                nextOverrides[key] = validated
            }
            let needsWrite = snapshot.overrides[key] != nextOverrides[key]
            var nextState: State? = nil
            if needsWrite {
                try writeDocument(
                    overrides: nextOverrides,
                    preservedUnknownOverrides: snapshot.preservedUnknownOverrides,
                    migratedLegacyDefaults: snapshot.migratedLegacyDefaults
                )
                var updated = snapshot
                updated.overrides = nextOverrides
                nextState = updated
            }
            return ((old: old, new: validated, changed: old != validated), nextState)
        }
    }

    /// Validates every key/value in `updates`, then commits all changes in one atomic disk write.
    @discardableResult
    public func setValues(_ updates: [String: SettingValue]) throws -> [String: (old: SettingValue, new: SettingValue, changed: Bool)] {
        var validatedPairs: [(descriptor: SettingDescriptor, value: SettingValue)] = []
        validatedPairs.reserveCapacity(updates.count)
        for key in updates.keys.sorted() {
            guard let descriptor = SettingsRegistry.descriptor(for: key) else {
                throw LuttyError.message("Unknown setting '\(key)'.")
            }
            let validated = try descriptor.validate(updates[key]!)
            validatedPairs.append((descriptor, validated))
        }
        return try withLockedTransaction { snapshot in
            var nextOverrides = snapshot.overrides
            var results: [String: (old: SettingValue, new: SettingValue, changed: Bool)] = [:]
            results.reserveCapacity(validatedPairs.count)
            var needsWrite = false
            for (descriptor, validated) in validatedPairs {
                let key = descriptor.key
                let old = snapshot.overrides[key] ?? descriptor.defaultValue
                if validated == descriptor.defaultValue {
                    if nextOverrides.removeValue(forKey: key) != nil { needsWrite = true }
                } else if nextOverrides[key] != validated {
                    nextOverrides[key] = validated
                    needsWrite = true
                }
                results[key] = (old: old, new: validated, changed: old != validated)
            }
            var nextState: State? = nil
            if needsWrite {
                try writeDocument(
                    overrides: nextOverrides,
                    preservedUnknownOverrides: snapshot.preservedUnknownOverrides,
                    migratedLegacyDefaults: snapshot.migratedLegacyDefaults
                )
                var updated = snapshot
                updated.overrides = nextOverrides
                nextState = updated
            }
            return (results, nextState)
        }
    }

    /// Resets one setting key back to its default. Returns whether an override was cleared.
    @discardableResult
    public func reset(key: String) throws -> Bool {
        let resetKeys = try reset(keys: [key])
        return !resetKeys.isEmpty
    }

    /// Validates every key in `keys`, removes any active overrides, and writes once atomically.
    @discardableResult
    public func reset(keys: [String]) throws -> [String] {
        let uniqueSorted = Array(Set(keys)).sorted()
        for key in uniqueSorted {
            guard SettingsRegistry.descriptor(for: key) != nil else {
                throw LuttyError.message("Unknown setting '\(key)'.")
            }
        }
        return try withLockedTransaction { snapshot in
            let resetKeys = uniqueSorted.filter { snapshot.overrides[$0] != nil }
            guard !resetKeys.isEmpty else { return ([], nil) }
            var nextOverrides = snapshot.overrides
            for key in resetKeys { nextOverrides.removeValue(forKey: key) }
            try writeDocument(
                overrides: nextOverrides,
                preservedUnknownOverrides: snapshot.preservedUnknownOverrides,
                migratedLegacyDefaults: snapshot.migratedLegacyDefaults
            )
            var updated = snapshot
            updated.overrides = nextOverrides
            return (resetKeys, updated)
        }
    }

    /// Resets every overridden setting in `section`. For `.privacy`, resets all network/permission settings.
    @discardableResult
    public func resetSection(_ section: SettingSection) throws -> [String] {
        let descriptors: [SettingDescriptor]
        if section == .privacy {
            let direct = SettingsRegistry.entries(in: .privacy)
            let privacy = SettingsRegistry.privacyDescriptors
            var seen: Set<String> = []
            descriptors = (direct + privacy).filter { seen.insert($0.key).inserted }
        } else {
            descriptors = SettingsRegistry.entries(in: section)
        }
        let sectionKeys = Set(descriptors.map(\.key))
        return try withLockedTransaction { snapshot in
            let resetKeys = snapshot.overrides.keys.filter(sectionKeys.contains).sorted()
            guard !resetKeys.isEmpty else { return ([], nil) }
            var nextOverrides = snapshot.overrides
            for key in resetKeys { nextOverrides.removeValue(forKey: key) }
            try writeDocument(
                overrides: nextOverrides,
                preservedUnknownOverrides: snapshot.preservedUnknownOverrides,
                migratedLegacyDefaults: snapshot.migratedLegacyDefaults
            )
            var updated = snapshot
            updated.overrides = nextOverrides
            return (resetKeys, updated)
        }
    }

    /// Resets every overridden setting across all sections, keeping the one-time legacy migration marker
    /// and any preserved unknown keys intact.
    @discardableResult
    public func resetAll() throws -> [String] {
        try withLockedTransaction { snapshot in
            let resetKeys = snapshot.overrides.keys.sorted()
            guard !resetKeys.isEmpty else { return ([], nil) }
            try writeDocument(
                overrides: [:],
                preservedUnknownOverrides: snapshot.preservedUnknownOverrides,
                migratedLegacyDefaults: snapshot.migratedLegacyDefaults
            )
            var updated = snapshot
            updated.overrides = [:]
            return (resetKeys, updated)
        }
    }

    /// Exports versioned, pretty-printed, sorted-keys JSON containing only overridden values.
    public func exportData() throws -> Data {
        let snapshot = state.withLock { $0 }
        if let loadError = snapshot.loadError {
            throw LuttyError.message(loadError)
        }
        let document = ExportDocument(version: Self.currentVersion, overrides: snapshot.overrides)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(document)
    }

    /// Reads a regular settings JSON file nonblockingly up to `maximumFileBytes`.
    public static func readSettingsFile(at url: URL) throws -> Data {
        do {
            return try BoundedInput.readRegularFile(
                url,
                limit: maximumFileBytes,
                limitMessage: "The settings file exceeds the 1 MiB limit."
            )
        } catch let error as BoundedInput.Invalid {
            throw LuttyError.message(error.message)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain {
            let reason = String(cString: strerror(Int32(error.code)))
            throw LuttyError.message("Could not read settings file at \(url.path): \(reason).")
        } catch {
            throw LuttyError.message("Could not read settings file at \(url.path): \(error.localizedDescription)")
        }
    }

    /// Reads and validates an imported settings JSON file from disk.
    public func importPlan(fromFileAt url: URL) throws -> SettingsImportPlan {
        let data = try Self.readSettingsFile(at: url)
        return try importPlan(from: data)
    }

    /// Validates an imported settings JSON payload and computes the diff against current effective values.
    public func importPlan(from data: Data) throws -> SettingsImportPlan {
        guard data.count <= Self.maximumFileBytes else {
            throw LuttyError.message("The settings file exceeds the 1 MiB limit.")
        }
        let snapshot = state.withLock { $0 }
        if let loadError = snapshot.loadError {
            throw LuttyError.message(loadError)
        }
        let document: DiskDocument
        do {
            document = try JSONDecoder().decode(DiskDocument.self, from: data)
        } catch {
            throw LuttyError.message("Invalid settings JSON: \(error.localizedDescription)")
        }
        if document.version > Self.currentVersion {
            throw LuttyError.message("This settings file (version \(document.version)) requires a newer version of Lutty.")
        }
        guard document.version >= 1 else {
            throw LuttyError.message("Unsupported settings file version \(document.version).")
        }

        var unknownKeys: [String] = []
        var validatedEntries: [String: SettingValue] = [:]
        var changes: [SettingsImportChange] = []
        var unchangedCount = 0

        for key in document.overrides.keys.sorted() {
            guard let rawValue = document.overrides[key] else { continue }
            guard let descriptor = SettingsRegistry.descriptor(for: key) else {
                unknownKeys.append(key)
                continue
            }
            guard let settingValue = rawValue.toSettingValue() else {
                throw LuttyError.message("Setting '\(key)' has an unsupported JSON value type.")
            }
            let validated = try descriptor.validate(settingValue)
            validatedEntries[key] = validated
            let current = snapshot.overrides[key] ?? descriptor.defaultValue
            if current != validated {
                changes.append(SettingsImportChange(key: key, oldValue: current, newValue: validated))
            } else {
                unchangedCount += 1
            }
        }

        return SettingsImportPlan(
            version: document.version,
            changes: changes,
            unchangedCount: unchangedCount,
            unknownKeys: unknownKeys,
            validatedEntries: validatedEntries
        )
    }

    /// Applies a validated import plan using merge semantics: only mentioned known keys are updated;
    /// values equal to their defaults are removed from overrides; unknown keys are ignored.
    public func applyImport(_ plan: SettingsImportPlan) throws {
        try withLockedTransaction { snapshot in
            var nextOverrides = snapshot.overrides
            var didMutate = false
            for key in plan.validatedEntries.keys.sorted() {
                guard let descriptor = SettingsRegistry.descriptor(for: key),
                      let value = plan.validatedEntries[key] else { continue }
                let validated = try descriptor.validate(value)
                if validated == descriptor.defaultValue {
                    if nextOverrides.removeValue(forKey: key) != nil { didMutate = true }
                } else if nextOverrides[key] != validated {
                    nextOverrides[key] = validated
                    didMutate = true
                }
            }
            guard didMutate else { return ((), nil) }
            try writeDocument(
                overrides: nextOverrides,
                preservedUnknownOverrides: snapshot.preservedUnknownOverrides,
                migratedLegacyDefaults: snapshot.migratedLegacyDefaults
            )
            var updated = snapshot
            updated.overrides = nextOverrides
            return ((), updated)
        }
    }

    /// Atomically applies migrated legacy overrides (without clobbering existing overrides) and marks migration complete.
    package func commitLegacyMigration(overrides imported: [String: SettingValue]) throws -> [String] {
        try withLockedTransaction { snapshot in
            guard !snapshot.migratedLegacyDefaults else { return ([], nil) }
            var nextOverrides = snapshot.overrides
            var migratedKeys: [String] = []
            for key in imported.keys.sorted() {
                guard nextOverrides[key] == nil,
                      let descriptor = SettingsRegistry.descriptor(for: key),
                      let raw = imported[key],
                      let validated = try? descriptor.validate(raw),
                      validated != descriptor.defaultValue else {
                    continue
                }
                nextOverrides[key] = validated
                migratedKeys.append(key)
            }
            try writeDocument(
                overrides: nextOverrides,
                preservedUnknownOverrides: snapshot.preservedUnknownOverrides,
                migratedLegacyDefaults: true
            )
            var updated = snapshot
            updated.overrides = nextOverrides
            updated.migratedLegacyDefaults = true
            return (migratedKeys, updated)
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
                throw LuttyError.message("Could not lock settings store at \(directory.path): \(error.localizedDescription)")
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
            let message = Self.loadProblem(error)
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
        overrides: [String: SettingValue],
        preservedUnknownOverrides: [String: RawJSONValue],
        migratedLegacyDefaults: Bool
    ) throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        var serializedOverrides = preservedUnknownOverrides
        for (key, value) in overrides {
            serializedOverrides[key] = RawJSONValue(value)
        }
        let document = DiskDocument(
            version: Self.currentVersion,
            overrides: serializedOverrides,
            migratedLegacyDefaults: migratedLegacyDefaults
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(document)
        try data.write(to: fileURL, options: .atomic)
    }

    private static func loadInitialState(from url: URL) -> State {
        let identity = FileStatIdentity.stat(at: url)
        do {
            return try readDiskState(from: url)
        } catch {
            return State(loadError: loadProblem(error), fileIdentity: identity)
        }
    }

    private static func loadProblem(_ error: any Error) -> String {
        (error as? LuttyError)?.localizedDescription ?? unreadable("The settings file can’t be opened.")
    }

    private static func unreadable(_ reason: String, updating: Bool = false) -> String {
        reason + " Until Lutty can read it, it uses the default settings and saves no changes. "
            + (updating ? "Update Lutty, or move overrides.json to the Trash to start again."
                : "Move overrides.json to the Trash to start again.")
    }

    private static func readDiskState(from url: URL) throws -> State {
        let identity = FileStatIdentity.stat(at: url)
        let data: Data
        do {
            data = try BoundedInput.readRegularFile(
                url,
                limit: maximumFileBytes,
                limitMessage: "The settings file exceeds the 1 MiB limit."
            )
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return State(fileIdentity: nil)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return State(fileIdentity: nil)
        } catch let error as BoundedInput.Invalid {
            throw LuttyError.message(unreadable(error.message))
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain {
            let reason = String(cString: strerror(Int32(error.code)))
            throw LuttyError.message(unreadable("The settings file can’t be opened: \(reason)."))
        }
        let document: DiskDocument
        do {
            document = try JSONDecoder().decode(DiskDocument.self, from: data)
        } catch {
            throw LuttyError.message(unreadable("The settings file is damaged."))
        }
        if document.version > currentVersion {
            throw LuttyError.message(unreadable("A newer version of Lutty saved the settings file.", updating: true))
        }
        guard document.version >= 1 else {
            throw LuttyError.message(unreadable("The settings file is damaged."))
        }
        var validOverrides: [String: SettingValue] = [:]
        var preservedUnknown: [String: RawJSONValue] = [:]
        for (key, rawValue) in document.overrides {
            guard let descriptor = SettingsRegistry.descriptor(for: key) else {
                preservedUnknown[key] = rawValue
                continue
            }
            guard let settingValue = rawValue.toSettingValue(),
                  let validated = try? descriptor.validate(settingValue),
                  validated != descriptor.defaultValue else {
                continue
            }
            validOverrides[key] = validated
        }
        return State(
            overrides: validOverrides,
            preservedUnknownOverrides: preservedUnknown,
            migratedLegacyDefaults: document.migratedLegacyDefaults ?? false,
            loadError: nil,
            fileIdentity: identity
        )
    }
}
