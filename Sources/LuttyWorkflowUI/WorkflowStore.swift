import AppKit
import Foundation
import LuttyCore
import Observation
import LuttyDesignSystem

/// How Batch Apply handles source-specific `.object` smart mask layers so tracks are never copied between files (Plan 15).
package enum BatchObjectMaskHandling: String, CaseIterable, Hashable, Sendable {
    case skipLayer
    case mapToSubject

    package var title: String {
        switch self {
        case .skipLayer: "Skip layer"
        case .mapToSubject: "Map to Subject"
        }
    }

    package var consequenceSummary: String {
        switch self {
        case .skipLayer: "skipped"
        case .mapToSubject: "mapped to Subject"
        }
    }

    package var previewNote: String {
        switch self {
        case .skipLayer: "Object mask skipped (source-specific)"
        case .mapToSubject: "Object mask mapped to Subject"
        }
    }
}

@MainActor @Observable
package final class WorkflowStore {
    private struct Saved: Codable {
        var lastExport: QuickExportConfiguration?
    }

    private static let defaultsKey = "lutty.workflow.v1"
    private let defaults: UserDefaults
    private let recipeStore: RecipeLibraryStore
    private var saved: Saved
    private var storedRecipes: [SavedEditRecipe] = []
    private var marksTable = MediaMarkTable()
    /// Invoked when live marks change via `applyMarks(_:)` with only the changed entries so the library writes dirty rows.
    package var onMarkDeltasChanged: (([URL: MediaMark]) -> Void)?
    /// Invoked whenever `markRevision` advances (marks or the mark filter changed).
    package var onMarkVisibilityChanged: (() -> Void)?
    /// The one library filter's mark (`Workspace.libraryFilter`). Session-only, like search and kind.
    package var mediaMarkFilter: MediaMark? {
        didSet { if oldValue != mediaMarkFilter { markRevision += 1 } }
    }
    package private(set) var markRevision = 0 {
        didSet { if oldValue != markRevision { onMarkVisibilityChanged?() } }
    }
    /// The recipe and groups Batch's Apply section commits to the selection.
    package var selectedBatchRecipeID: UUID?
    package var batchRecipeGroups: Set<RecipeGroup> = []
    /// When true and the selected recipe uses point-focus Lens Blur, switch each target to Auto Foreground.
    package var batchAutoFocusDepth = false
    /// How Batch Apply handles source-specific `.object` smart mask layers in recipes and workflows.
    package var batchObjectMaskHandling: BatchObjectMaskHandling = .skipLayer

    package init(defaults: UserDefaults = .standard, recipeStore: RecipeLibraryStore = .shared) {
        self.defaults = defaults
        self.recipeStore = recipeStore
        saved = defaults.data(forKey: Self.defaultsKey).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        storedRecipes = recipeStore.list()
    }

    package var lastExport: QuickExportConfiguration? {
        get { saved.lastExport }
        set {
            saved.lastExport = newValue
            save()
        }
    }

    package var recipes: [PortableEditRecipe] { storedRecipes.map(\.recipe) }
    package var batchRecipe: PortableEditRecipe? { recipes.first { $0.id == selectedBatchRecipeID } }

    package func reloadRecipes() {
        let fresh = recipeStore.list()
        if fresh != storedRecipes {
            storedRecipes = fresh
        }
    }

    package func saveRecipe(_ recipe: PortableEditRecipe) {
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

    package func removeRecipe(_ id: UUID) {
        try? recipeStore.remove(id: id)
        storedRecipes = recipeStore.list()
        if selectedBatchRecipeID == id { selectBatchRecipe(nil) }
    }

    package func selectBatchRecipe(_ id: UUID?) {
        selectedBatchRecipeID = id
        batchRecipeGroups = batchRecipe?.groups ?? []
        batchAutoFocusDepth = false
        batchObjectMaskHandling = .skipLayer
    }

    package var persistedMarks: [String: MediaMark]? { marksTable.persistedMarks }

    package func mark(for url: URL) -> MediaMark { marksTable.mark(for: url) }

    /// The marks of many files at once, by their `MediaMarkTable.pathKey`.
    package func marks(forKeys keys: [String]) -> [MediaMark] { marksTable.marks(forKeys: keys) }

    package func visibleMarkedMedia(_ urls: [URL]) -> [URL] {
        guard let filter = mediaMarkFilter else { return urls }
        return urls.filter { mark(for: $0) == filter }
    }

    /// Single live write entry point for marks, driven by `WorkspaceMarks` undo/redo
    /// (`applyMarkChanges` / `applyHistoryMarks`). Applies each mark in `changes` and returns the
    /// previous mark for every URL whose mark changed.
    @discardableResult
    package func applyMarks(_ changes: [URL: MediaMark]) -> [URL: MediaMark] {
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
    package func replaceMarks(_ persisted: [String: MediaMark]?) {
        let updated = MediaMarkTable(persisted)
        guard updated != marksTable else { return }
        marksTable = updated
        markRevision += 1
    }

    /// Moves a mark during relink in the live projection; the caller persists the updated library snapshot.
    @discardableResult
    package func relinkMark(from old: URL, to replacement: URL) -> Bool {
        guard marksTable.relink(from: old, to: replacement) else { return false }
        markRevision += 1
        return true
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(saved) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

extension MediaMark {
    package var icon: String {
        switch self {
        case .unmarked: "star.slash"
        case .pick: "star.fill"
        case .reject: "xmark.circle.fill"
        }
    }
}
