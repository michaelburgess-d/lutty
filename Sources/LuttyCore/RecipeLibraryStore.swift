import Foundation

/// A saved portable edit recipe persisted in the app-wide `RecipeLibraryStore` (Plan 114 §2.3).
public struct SavedEditRecipe: Codable, Equatable, Identifiable, Sendable {
    public static let maxNameLength = 128

    public let id: UUID
    public var name: String
    public var recipe: PortableEditRecipe
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID? = nil,
        name: String,
        recipe: PortableEditRecipe,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id ?? recipe.id
        self.name = name
        var namedRecipe = recipe
        namedRecipe.name = name
        self.recipe = namedRecipe
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public static func validatedName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxNameLength else {
            throw LuttyError.message("Give the saved recipe a name of 1 to \(maxNameLength) characters.")
        }
        return trimmed
    }
}

/// App-wide saved edit recipe library shared between Lutty and `lutty-cli` (Plan 114 §2.3).
/// Stores one `.lutty-recipe.json` per recipe under `~/Library/Application Support/Lutty/Recipes/`
/// with POSIX locking, atomic writes, and a 4 MiB per-file size limit.
public final class RecipeLibraryStore: Sendable {
    public static let maxFileSize = 4 * 1024 * 1024
    public static let fileSuffix = ".lutty-recipe.json"

    public let directory: URL
    private var lockURL: URL { directory.appending(path: ".lock") }
    private var legacyMarkerURL: URL { directory.appending(path: ".legacy-imported.json") }

    public init(directory: URL) {
        self.directory = directory
    }

    public static var shared: RecipeLibraryStore {
        if let override = ProcessInfo.processInfo.environment["LUTTY_RECIPES_DIR"], !override.isEmpty {
            return RecipeLibraryStore(directory: URL(fileURLWithPath: override, isDirectory: true))
        }
        return RecipeLibraryStore(
            directory: URL.applicationSupportDirectory.appending(path: "Lutty/Recipes", directoryHint: .isDirectory)
        )
    }

    public func fileURL(for id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString)\(Self.fileSuffix)")
    }

    public func list() -> [SavedEditRecipe] {
        readAllRecipes()
    }

    public func find(nameOrID query: String) -> SavedEditRecipe? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let entries = list()
        if let id = UUID(uuidString: trimmed), let match = entries.first(where: { $0.id == id || $0.recipe.id == id }) {
            return match
        }
        if let exact = entries.first(where: { $0.name == trimmed }) {
            return exact
        }
        return entries.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame })
    }

    @discardableResult
    public func save(_ entry: SavedEditRecipe) throws -> SavedEditRecipe {
        let validName = try SavedEditRecipe.validatedName(entry.name)
        var normalized = entry
        normalized.name = validName
        normalized.recipe.name = validName
        try withLock {
            try writeEntry(normalized)
        }
        return normalized
    }

    @discardableResult
    public func rename(id: UUID, to name: String) throws -> SavedEditRecipe {
        let validName = try SavedEditRecipe.validatedName(name)
        return try withLock {
            let existing = readAllRecipes()
            guard var target = existing.first(where: { $0.id == id || $0.recipe.id == id }) else {
                throw LuttyError.message("The saved recipe was not found.")
            }
            if existing.contains(where: { $0.id != target.id && $0.name.caseInsensitiveCompare(validName) == .orderedSame }) {
                throw LuttyError.message("A saved recipe named \(validName) already exists.")
            }
            guard target.name != validName else { return target }
            target.name = validName
            target.recipe.name = validName
            target.updatedAt = Date()
            try writeEntry(target)
            return target
        }
    }

    public func remove(id: UUID) throws {
        try withLock {
            let direct = fileURL(for: id)
            if FileManager.default.fileExists(atPath: direct.path) {
                try FileManager.default.removeItem(at: direct)
                return
            }
            // Also scan in case a recipe file was dropped in under a custom filename.
            for url in recipeFileURLs() {
                if let entry = readEntry(from: url), entry.id == id || entry.recipe.id == id {
                    try FileManager.default.removeItem(at: url)
                    return
                }
            }
            throw LuttyError.message("The saved recipe was not found.")
        }
    }

    /// Idempotent one-time migration from legacy `UserDefaults` (`lutty.workflow.v1`) recipes.
    /// Never modifies or deletes legacy `UserDefaults` data for downgrade safety.
    @discardableResult
    public func importLegacyRecipesIfNeeded(_ legacy: [SavedEditRecipe]) throws -> Int {
        guard !legacy.isEmpty else { return 0 }
        return try withLock {
            var importedIDs = readLegacyImportedIDs()
            let existing = readAllRecipes()
            var existingIDs = Set(existing.map(\.id))
            existingIDs.formUnion(existing.map(\.recipe.id))
            var importedCount = 0
            var markerChanged = false

            for entry in legacy {
                guard !importedIDs.contains(entry.id) && !importedIDs.contains(entry.recipe.id) else {
                    continue
                }
                importedIDs.insert(entry.id)
                importedIDs.insert(entry.recipe.id)
                markerChanged = true

                guard !existingIDs.contains(entry.id) && !existingIDs.contains(entry.recipe.id) else {
                    continue
                }
                guard let validName = try? SavedEditRecipe.validatedName(entry.name) else { continue }
                var normalized = entry
                normalized.name = validName
                normalized.recipe.name = validName
                try writeEntry(normalized)
                existingIDs.insert(normalized.id)
                existingIDs.insert(normalized.recipe.id)
                importedCount += 1
            }

            if markerChanged {
                try writeLegacyImportedIDs(importedIDs)
            }
            return importedCount
        }
    }

    // MARK: - Private I/O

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
            throw LuttyError.message("Could not lock the saved recipe library.")
        }
        guard let result else {
            throw LuttyError.message("Could not access the saved recipe library.")
        }
        return try result.get()
    }

    private func recipeFileURLs() -> [URL] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .creationDateKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return urls.filter { $0.lastPathComponent.hasSuffix(Self.fileSuffix) }
    }

    private func readAllRecipes() -> [SavedEditRecipe] {
        var byID: [UUID: SavedEditRecipe] = [:]
        for url in recipeFileURLs() {
            guard let entry = readEntry(from: url) else { continue }
            if let existing = byID[entry.id] {
                if entry.updatedAt > existing.updatedAt {
                    byID[entry.id] = entry
                }
            } else {
                byID[entry.id] = entry
            }
        }
        return byID.values.sorted { left, right in
            if left.updatedAt != right.updatedAt {
                return left.updatedAt > right.updatedAt
            }
            let nameOrder = left.name.localizedCaseInsensitiveCompare(right.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return left.id.uuidString < right.id.uuidString
        }
    }

    private func readEntry(from url: URL) -> SavedEditRecipe? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Self.maxFileSize + 1),
              data.count <= Self.maxFileSize else {
            return nil
        }
        let decoder = JSONDecoder()
        if let saved = try? decoder.decode(SavedEditRecipe.self, from: data),
           (1...PortableEditRecipe.currentVersion).contains(saved.recipe.version),
           !saved.recipe.groups.isEmpty {
            return saved
        }
        // Fallback: support raw `PortableEditRecipe` `.lutty-recipe.json` files placed directly in the folder.
        if let portable = try? decoder.decode(PortableEditRecipe.self, from: data),
           (1...PortableEditRecipe.currentVersion).contains(portable.version),
           !portable.groups.isEmpty {
            let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            let created = values?.creationDate ?? values?.contentModificationDate ?? Date.distantPast
            let updated = values?.contentModificationDate ?? created
            return SavedEditRecipe(id: portable.id, name: portable.name, recipe: portable, createdAt: created, updatedAt: updated)
        }
        return nil
    }

    private func writeEntry(_ entry: SavedEditRecipe) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(entry)
        guard data.count <= Self.maxFileSize else {
            throw LuttyError.message("The saved recipe exceeds the 4 MiB limit.")
        }
        let target = fileURL(for: entry.id)
        try data.write(to: target, options: .atomic)
    }

    private func readLegacyImportedIDs() -> Set<UUID> {
        guard FileManager.default.fileExists(atPath: legacyMarkerURL.path),
              let handle = try? FileHandle(forReadingFrom: legacyMarkerURL) else {
            return []
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Self.maxFileSize),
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
