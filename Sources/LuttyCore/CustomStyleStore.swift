import Foundation

/// App-wide custom style library shared between Lutty and `lutty-cli` (Plan 114 §2.2).
/// Stored at `~/Library/Application Support/Lutty/Custom Styles/styles.json` with POSIX locking,
/// atomic writes, and a 4 MiB size limit.
public final class CustomStyleStore: Sendable {
    public static let maximumSize = 4 * 1024 * 1024

    public let directory: URL
    public var fileURL: URL { directory.appending(path: "styles.json") }
    private var lockURL: URL { directory.appending(path: ".lock") }
    private var legacyMarkerURL: URL { directory.appending(path: ".legacy-imported.json") }

    public init(directory: URL) {
        self.directory = directory
    }

    public static var shared: CustomStyleStore {
        if let override = ProcessInfo.processInfo.environment["LUTTY_CUSTOM_STYLES_DIR"], !override.isEmpty {
            return CustomStyleStore(directory: URL(fileURLWithPath: override, isDirectory: true))
        }
        return CustomStyleStore(
            directory: URL.applicationSupportDirectory.appending(path: "Lutty/Custom Styles", directoryHint: .isDirectory)
        )
    }

    public func load() -> [CustomAdjustmentStyle] {
        (try? readStyles(from: fileURL)) ?? []
    }

    public func save(_ styles: [CustomAdjustmentStyle]) throws {
        try validate(styles)
        try withLock {
            try writeStyles(styles)
        }
    }

    @discardableResult
    public func upsert(_ style: CustomAdjustmentStyle) throws -> [CustomAdjustmentStyle] {
        let validName = try CustomAdjustmentStyle.validatedName(style.name)
        var normalized = style
        normalized.name = validName
        normalized.adjustments = normalized.adjustments.withoutVignette
        return try withLock {
            var styles = try readStylesIfPresent()
            if let existingIndex = styles.firstIndex(where: { $0.id == normalized.id }) {
                if styles.contains(where: { $0.id != normalized.id && $0.name.caseInsensitiveCompare(validName) == .orderedSame }) {
                    throw LuttyError.message("A custom style named \(validName) already exists.")
                }
                styles[existingIndex] = normalized
            } else if let nameIndex = styles.firstIndex(where: { $0.name.caseInsensitiveCompare(validName) == .orderedSame }) {
                var updated = normalized
                updated.createdAt = styles[nameIndex].createdAt
                styles[nameIndex] = updated
            } else {
                styles.append(normalized)
            }
            try writeStyles(styles)
            return styles
        }
    }

    @discardableResult
    public func rename(id: UUID, to name: String) throws -> [CustomAdjustmentStyle] {
        let validName = try CustomAdjustmentStyle.validatedName(name)
        return try withLock {
            var styles = try readStylesIfPresent()
            guard let index = styles.firstIndex(where: { $0.id == id }) else {
                throw LuttyError.message("The custom style was not found.")
            }
            if styles.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(validName) == .orderedSame }) {
                throw LuttyError.message("A custom style named \(validName) already exists.")
            }
            guard styles[index].name != validName else { return styles }
            styles[index].name = validName
            styles[index].updatedAt = Date()
            try writeStyles(styles)
            return styles
        }
    }

    @discardableResult
    public func remove(id: UUID) throws -> [CustomAdjustmentStyle] {
        try withLock {
            var styles = try readStylesIfPresent()
            let countBefore = styles.count
            styles.removeAll { $0.id == id }
            if styles.count != countBefore {
                try writeStyles(styles)
            }
            return styles
        }
    }

    /// Puts back a style `remove(id:)` deleted, at the place it had. Something saved since then is never
    /// overwritten: if its name was taken, the restored style gets a number, and restoring twice adds it once.
    @discardableResult
    public func restore(_ style: CustomAdjustmentStyle, at index: Int) throws -> [CustomAdjustmentStyle] {
        let validName = try CustomAdjustmentStyle.validatedName(style.name)
        return try withLock {
            var styles = try readStylesIfPresent()
            guard !styles.contains(where: { $0.id == style.id }) else { return styles }
            let taken = Set(styles.map { $0.name.lowercased() })
            var restored = style
            restored.name = validName
            var number = 2
            while taken.contains(restored.name.lowercased()) {
                let suffix = " \(number)"
                // Shortens a name already at the length limit, so the number always fits.
                restored.name = try CustomAdjustmentStyle.validatedName(
                    String(validName.prefix(CustomAdjustmentStyle.maxNameLength - suffix.count)) + suffix
                )
                number += 1
            }
            styles.insert(restored, at: min(max(0, index), styles.count))
            try writeStyles(styles)
            return styles
        }
    }

    /// Idempotent union-by-`id` and case-insensitive name deduplication for legacy per-project
    /// `library_meta.customStyles`. Never mutates or deletes the caller's legacy rows.
    @discardableResult
    public func mergeLegacyStyles(_ legacy: [CustomAdjustmentStyle]) throws -> [CustomAdjustmentStyle] {
        guard !legacy.isEmpty else { return load() }
        return try withLock {
            var styles = try readStylesIfPresent()
            var importedIDs = readLegacyImportedIDs()
            var existingIDs = Set(styles.map(\.id))
            var existingLowerNames = Set(styles.map { $0.name.lowercased() })
            var stylesChanged = false
            var markerChanged = false

            for item in legacy {
                guard !importedIDs.contains(item.id) else { continue }
                importedIDs.insert(item.id)
                markerChanged = true

                guard let validName = try? CustomAdjustmentStyle.validatedName(item.name) else { continue }
                if existingIDs.contains(item.id) || existingLowerNames.contains(validName.lowercased()) {
                    continue
                }
                var normalized = item
                normalized.name = validName
                normalized.adjustments = normalized.adjustments.withoutVignette
                styles.append(normalized)
                existingIDs.insert(normalized.id)
                existingLowerNames.insert(validName.lowercased())
                stylesChanged = true
            }

            if stylesChanged {
                try writeStyles(styles)
            }
            if markerChanged {
                try writeLegacyImportedIDs(importedIDs)
            }
            return styles
        }
    }

    // MARK: - Private I/O

    private func validate(_ styles: [CustomAdjustmentStyle]) throws {
        var seenIDs: Set<UUID> = []
        var seenNames: Set<String> = []
        for style in styles {
            let name = try CustomAdjustmentStyle.validatedName(style.name)
            guard seenIDs.insert(style.id).inserted else {
                throw LuttyError.message("The custom style library contains duplicate identifiers.")
            }
            guard seenNames.insert(name.lowercased()).inserted else {
                throw LuttyError.message("The custom style library contains duplicate names.")
            }
        }
    }

    private func withLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        var result: Result<T, Error>?
        do {
            try POSIXFileLock.withExclusiveLock(
                at: lockURL,
                createParentDirectory: false,
                timeout: .seconds(2),
                checkCancellation: true
            ) {
                do {
                    try Task.checkCancellation()
                    result = .success(try body())
                } catch {
                    result = .failure(error)
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch is POSIXError {
            throw LuttyError.message("Could not lock the custom style library.")
        }
        guard let result else {
            throw LuttyError.message("Could not access the custom style library.")
        }
        return try result.get()
    }

    private func readStylesIfPresent() throws -> [CustomAdjustmentStyle] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        return try readStyles(from: fileURL)
    }

    private func readStyles(from url: URL) throws -> [CustomAdjustmentStyle] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: Self.maximumSize + 1) ?? Data()
        guard bytes.count <= Self.maximumSize else {
            throw LuttyError.message("The custom style library exceeds the 4 MiB limit.")
        }
        let decoder = JSONDecoder()
        return try decoder.decode([CustomAdjustmentStyle].self, from: bytes)
    }

    private func writeStyles(_ styles: [CustomAdjustmentStyle]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(styles)
        guard data.count <= Self.maximumSize else {
            throw LuttyError.message("The custom style library exceeds the 4 MiB limit.")
        }
        try data.write(to: fileURL, options: .atomic)
    }

    private func readLegacyImportedIDs() -> Set<UUID> {
        guard FileManager.default.fileExists(atPath: legacyMarkerURL.path),
              let handle = try? FileHandle(forReadingFrom: legacyMarkerURL) else {
            return []
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Self.maximumSize),
              let ids = try? JSONDecoder().decode([UUID].self, from: data) else {
            return []
        }
        return Set(ids)
    }

    private func writeLegacyImportedIDs(_ ids: Set<UUID>) throws {
        let sorted = ids.sorted { $0.uuidString < $1.uuidString }
        let data = try JSONEncoder().encode(sorted)
        try data.write(to: legacyMarkerURL, options: .atomic)
    }
}
