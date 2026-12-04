import AppKit
import Foundation
import LuttyCore
import Observation

struct QuickExportConfiguration: Codable {
    var preset: String
    var aspect: String
    var location: Bool
    var settings: [String: String]
    var destination: URL?
    var stillSettings: [String: String]? = nil
    var videoSettings: [String: String]? = nil

    func settings(for source: URL) -> [String: String] {
        (GradeEngine.isVideo(source) ? videoSettings : stillSettings) ?? settings
    }
}

@MainActor @Observable
final class WorkflowStore {
    private struct Saved: Codable {
        var marks: [String: MediaMark] = [:]
        var recipes: [PortableEditRecipe] = []
        var lastExport: QuickExportConfiguration?
    }

    private static let defaultsKey = "lutty.workflow.v1"
    private let defaults: UserDefaults
    private var saved: Saved
    let recoveryMessage: String?
    var mediaMarkFilter: MediaMark? {
        didSet { if oldValue != mediaMarkFilter { markRevision += 1 } }
    }
    private(set) var markRevision = 0
    var batchQuery = ""
    var batchKind = MediaKind.all
    var batchMarkFilter: MediaMark?
    var selectedBatchRecipeID: UUID?
    var batchRecipeGroups: Set<RecipeGroup> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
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
            } else {
                saved = Saved()
            }
            recoveryMessage = nil
        } catch {
            saved = Saved()
            recoveryMessage = "Could not read saved recipes and marks. Workflow changes last only for this session. "
                + error.localizedDescription
        }
    }

    var lastExport: QuickExportConfiguration? {
        get { saved.lastExport }
        set {
            saved.lastExport = newValue
            save()
        }
    }

    var recipes: [PortableEditRecipe] { saved.recipes }
    var batchRecipe: PortableEditRecipe? { recipes.first { $0.id == selectedBatchRecipeID } }

    func saveRecipe(_ recipe: PortableEditRecipe) {
        if let index = saved.recipes.firstIndex(where: { $0.id == recipe.id }) {
            saved.recipes[index] = recipe
        } else {
            saved.recipes.append(recipe)
        }
        save()
    }

    func removeRecipe(_ id: UUID) {
        saved.recipes.removeAll { $0.id == id }
        if selectedBatchRecipeID == id { selectBatchRecipe(nil) }
        save()
    }

    func selectBatchRecipe(_ id: UUID?) {
        selectedBatchRecipeID = id
        batchRecipeGroups = batchRecipe?.groups ?? []
    }

    func mark(for url: URL) -> MediaMark { saved.marks[url.standardizedFileURL.path] ?? .unmarked }

    func visibleMarkedMedia(_ urls: [URL]) -> [URL] {
        guard let filter = mediaMarkFilter else { return urls }
        return urls.filter { mark(for: $0) == filter }
    }

    func visibleBatchMedia(_ urls: [URL]) -> [URL] {
        let kind = batchKind
        let query = batchQuery
        let filter = batchMarkFilter
        if kind == .all && query.isEmpty && filter == nil { return urls }
        return urls.filter { url in
            (kind == .all || (kind == .video) == GradeEngine.isVideo(url)) &&
                (query.isEmpty || url.lastPathComponent.localizedCaseInsensitiveContains(query)) &&
                (filter.map { $0 == mark(for: url) } ?? true)
        }
    }

    func mark(_ mark: MediaMark, urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        var updated = saved.marks
        for url in urls {
            let path = url.standardizedFileURL.path
            updated[path] = mark == .unmarked ? nil : mark
        }
        guard updated != saved.marks else { return }
        saved.marks = updated
        markRevision += 1
        save()
    }

    /// Runs only after SQLite has committed the corresponding edit move. Keep the source mark if either
    /// workflow record has changed in the meantime.
    func completeRelink(_ move: LibrarySnapshot.MarkRelink) -> Bool {
        guard recoveryMessage == nil else { return false }
        guard let source = saved.marks[move.source] else { return true }
        guard source == move.mark, saved.marks[move.destination] == nil else { return false }
        var updated = saved
        updated.marks[move.source] = nil
        updated.marks[move.destination] = source
        guard persist(updated) else { return false }
        saved = updated
        markRevision += 1
        return true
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
