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
    private var saved: Saved
    var mediaMarkFilter: MediaMark? {
        didSet { if oldValue != mediaMarkFilter { markRevision += 1 } }
    }
    private(set) var markRevision = 0
    var batchQuery = ""
    var batchKind = MediaKind.all
    var batchMarkFilter: MediaMark?
    var selectedBatchRecipeID: UUID?
    var batchRecipeGroups: Set<RecipeGroup> = []

    init() {
        saved = UserDefaults.standard.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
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

    func relink(from old: URL, to new: URL) {
        let oldPath = old.standardizedFileURL.path
        let newPath = new.standardizedFileURL.path
        guard oldPath != newPath, let previous = saved.marks.removeValue(forKey: oldPath) else { return }
        saved.marks[newPath] = previous
        markRevision += 1
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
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
