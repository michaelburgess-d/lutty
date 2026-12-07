import AppKit
import Foundation
import LuttyCore
import Observation

/// How Batch Apply handles source-specific `.object` smart mask layers so tracks are never copied between files (Plan 15).
enum BatchObjectMaskHandling: String, CaseIterable, Hashable, Sendable {
    case skipLayer
    case mapToSubject

    var title: String {
        switch self {
        case .skipLayer: "Skip layer"
        case .mapToSubject: "Map to Subject"
        }
    }

    var consequenceSummary: String {
        switch self {
        case .skipLayer: "skipped"
        case .mapToSubject: "mapped to Subject"
        }
    }

    var previewNote: String {
        switch self {
        case .skipLayer: "Object mask skipped (source-specific)"
        case .mapToSubject: "Object mask mapped to Subject"
        }
    }
}

@MainActor @Observable
final class WorkflowStore {
    private struct Saved: Codable {
        var marks: [String: MediaMark] = [:]
        var recipes: [PortableEditRecipe] = []
        var lastExport: QuickExportConfiguration?
        var marksMigrated: Bool? = nil
    }

    private static let defaultsKey = "lutty.workflow.v1"
    private let defaults: UserDefaults
    private let recipeStore: RecipeLibraryStore
    private var saved: Saved
    private var storedRecipes: [SavedEditRecipe] = []
    private var marksTable: MediaMarkTable
    /// Invoked when live marks change via `applyMarks(_:)` with only the changed entries so the library writes dirty rows.
    var onMarkDeltasChanged: (([URL: MediaMark]) -> Void)?
    /// Invoked whenever `markRevision` advances (marks or the mark filter changed).
    var onMarkVisibilityChanged: (() -> Void)?
    let recoveryMessage: String?
    /// The one library filter's mark (`Workspace.libraryFilter`). Session-only, like search and kind.
    var mediaMarkFilter: MediaMark? {
        didSet { if oldValue != mediaMarkFilter { markRevision += 1 } }
    }
    private(set) var markRevision = 0 {
        didSet { if oldValue != markRevision { onMarkVisibilityChanged?() } }
    }
    /// The recipe and groups Batch's Apply section commits to the selection.
    var selectedBatchRecipeID: UUID?
    var batchRecipeGroups: Set<RecipeGroup> = []
    /// When true and the selected recipe uses point-focus Lens Blur, switch each target to Auto Foreground.
    var batchAutoFocusDepth = false
    /// How Batch Apply handles source-specific `.object` smart mask layers in recipes and workflows.
    var batchObjectMaskHandling: BatchObjectMaskHandling = .skipLayer

    init(defaults: UserDefaults = .standard, recipeStore: RecipeLibraryStore = .shared) {
        self.defaults = defaults
        self.recipeStore = recipeStore
        do {
            if let value = defaults.object(forKey: Self.defaultsKey) {
                guard let data = value as? Data else {
                    throw LuttyError.message("The saved preferences have an unexpected format.")
                }
                let decoded = try JSONDecoder().decode(Saved.self, from: data)
                guard decoded.recipes.allSatisfy({ (1...PortableEditRecipe.currentVersion).contains($0.version) }) else {
                    throw LuttyError.message("A saved recipe requires a newer version of Lutty.")
                }
                saved = decoded
                // Live marks stay empty until folder slices load from `LibraryStore` after
                // one-time legacy migration from `legacyMarksForMigration`.
                marksTable = MediaMarkTable()
            } else {
                saved = Saved()
                marksTable = MediaMarkTable()
            }
            recoveryMessage = nil
        } catch {
            saved = Saved()
            marksTable = MediaMarkTable()
            recoveryMessage = "Could not read saved recipes and marks. Workflow changes last only for this session. "
                + error.localizedDescription
        }
        // Plan 115 §2.3: idempotent one-time migration of legacy UserDefaults recipes into app-wide RecipeLibraryStore,
        // keeping UserDefaults intact for downgrade safety.
        if recoveryMessage == nil, !saved.recipes.isEmpty {
            let legacyEntries = saved.recipes.map { SavedEditRecipe(id: $0.id, name: $0.name, recipe: $0) }
            _ = try? recipeStore.importLegacyRecipesIfNeeded(legacyEntries)
        }
        storedRecipes = recipeStore.list()
    }

    var lastExport: QuickExportConfiguration? {
        get { saved.lastExport }
        set {
            saved.lastExport = newValue
            save()
        }
    }

    var recipes: [PortableEditRecipe] { storedRecipes.map(\.recipe) }
    var batchRecipe: PortableEditRecipe? { recipes.first { $0.id == selectedBatchRecipeID } }

    func reloadRecipes() {
        let fresh = recipeStore.list()
        if fresh != storedRecipes {
            storedRecipes = fresh
        }
    }

    func saveRecipe(_ recipe: PortableEditRecipe) {
        let now = Date()
        let existingCreated = storedRecipes.first(where: { $0.id == recipe.id })?.createdAt ?? now
        let entry = SavedEditRecipe(
            id: recipe.id,
            name: recipe.name,
            recipe: recipe,
            createdAt: existingCreated,
            updatedAt: now
        )
        if (try? recipeStore.save(entry)) != nil {
            storedRecipes = recipeStore.list()
        } else if let index = storedRecipes.firstIndex(where: { $0.id == entry.id }) {
            storedRecipes[index] = entry
        } else {
            storedRecipes.insert(entry, at: 0)
        }
    }

    func removeRecipe(_ id: UUID) {
        try? recipeStore.remove(id: id)
        storedRecipes = recipeStore.list()
        if selectedBatchRecipeID == id { selectBatchRecipe(nil) }
    }

    func selectBatchRecipe(_ id: UUID?) {
        selectedBatchRecipeID = id
        batchRecipeGroups = batchRecipe?.groups ?? []
        batchAutoFocusDepth = false
        batchObjectMaskHandling = .skipLayer
    }

    var persistedMarks: [String: MediaMark]? { marksTable.persistedMarks }
    var legacyMarksForMigration: [String: MediaMark]? { recoveryMessage == nil ? saved.marks : nil }
    var legacyMarksAlreadyMigrated: Bool { saved.marksMigrated == true }

    func mark(for url: URL) -> MediaMark { marksTable.mark(for: url) }

    func visibleMarkedMedia(_ urls: [URL]) -> [URL] {
        guard let filter = mediaMarkFilter else { return urls }
        return urls.filter { mark(for: $0) == filter }
    }

    /// Single live write entry point for marks, driven by `WorkspaceMarks` undo/redo
    /// (`applyMarkChanges` / `applyHistoryMarks`). Applies each mark in `changes` and returns the
    /// previous mark for every URL whose mark changed.
    @discardableResult
    func applyMarks(_ changes: [URL: MediaMark]) -> [URL: MediaMark] {
        let previous = marksTable.applyMarks(changes)
        guard !previous.isEmpty else { return [:] }
        var deltas: [URL: MediaMark] = [:]
        deltas.reserveCapacity(previous.count)
        for url in previous.keys {
            let canonical = url.standardizedFileURL
            deltas[canonical] = marksTable.mark(for: canonical)
        }
        markRevision += 1
        onMarkDeltasChanged?(deltas)
        return previous
    }

    /// Replaces the live observable mark projection from the loaded library slice without triggering a write.
    func replaceMarks(_ persisted: [String: MediaMark]?) {
        let updated = MediaMarkTable(persisted)
        guard updated != marksTable else { return }
        marksTable = updated
        markRevision += 1
    }

    /// Moves a mark during relink in the live projection; the caller persists the updated library snapshot.
    @discardableResult
    func relinkMark(from old: URL, to replacement: URL) -> Bool {
        guard marksTable.relink(from: old, to: replacement) else { return false }
        markRevision += 1
        return true
    }

    /// Clears legacy `UserDefaults` marks once `library.sqlite` owns them so a future empty library never
    /// resurrects pre-migration flags.
    func completeLegacyMarksMigration() {
        guard recoveryMessage == nil else { return }
        let hadStoredValue = defaults.object(forKey: Self.defaultsKey) != nil
        guard !saved.marks.isEmpty || (hadStoredValue && saved.marksMigrated != true) else { return }
        saved.marks = [:]
        saved.marksMigrated = true
        save()
    }

    private func save() {
        _ = persist(saved)
    }

    private func persist(_ value: Saved) -> Bool {
        guard recoveryMessage == nil, let data = try? JSONEncoder().encode(value) else { return false }
        defaults.set(data, forKey: Self.defaultsKey)
        return true
    }
}

extension MediaMark {
    var icon: String {
        switch self {
        case .unmarked: "flag.slash"
        case .pick: "flag.fill"
        case .reject: "xmark.circle.fill"
        }
    }
}
