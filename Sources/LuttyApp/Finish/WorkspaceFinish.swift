import Foundation
import LuttyCore
import LuttyProject

/// The finishing screen (plan 188): every five-star photo with one look, Auto and crop, and one button to send them.
@MainActor
extension Workspace {
    /// Opens it for the open project's five-star photos. The Camera page and Cull both end here.
    func openFinish() {
        // The Camera page hands over while its files are still being added to the project.
        finish.open(from: projectSession.isTransitioning ? .camera : .project)
    }

    /// Why Style & Send cannot open, or nil.
    var finishUnavailableReason: String? {
        guard hasActiveProject else { return "Open or start a project first" }
        return media.isEmpty ? "Add photos or videos first" : nil
    }

    // MARK: - The order

    private static let finishOrderKey = "style-and-send"
    /// The order the project keeps for Style & Send. Empty until something is moved.
    private var finishOrder: [String] { libraryGlobal.profileGridOrder?[Self.finishOrderKey] ?? [] }

    /// The five-star files in the order they were put in, and new ones after them as the library has them.
    var finishPicks: [URL] {
        let picks = pickedMedia, order = finishOrder
        guard !order.isEmpty else { return picks }
        let places = Dictionary(order.enumerated().map { ($1, $0) }) { first, _ in first }
        return picks.enumerated().map { (places[LibraryPathKey.normalizedFilePath($1.path)] ?? .max, $0, $1) }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }

    /// Saves `picks` as the new order, as one step that can be undone. A file without its stars now keeps a place at the end.
    func reorderFinish(_ picks: [URL], moved: [URL], label: String, coalescingKey: String? = nil) {
        let here = Set(picks.map { LibraryPathKey.normalizedFilePath($0.path) })
        let before = finishOrder.map { URL(fileURLWithPath: $0, isDirectory: false) }
        let after = picks + before.filter { !here.contains($0.path) }
        guard editHistory.record(EditHistoryOrderChange(media: moved, before: before, after: after), label: label,
                                 coalescingKey: coalescingKey) else { return }
        saveFinishOrder(after)
        scheduleLibraryWrite()
    }

    func saveFinishOrder(_ order: [URL]) {
        var orders = libraryGlobal.profileGridOrder ?? [:]
        orders[Self.finishOrderKey] = order.isEmpty ? nil : order.map { LibraryPathKey.normalizedFilePath($0.path) }
        libraryGlobal.profileGridOrder = orders.isEmpty ? nil : orders
        pendingLibraryMutations.profileGridOrder = .some(libraryGlobal.profileGridOrder)
        profileGridOrderRevision += 1
    }
}

/// The looks a set of photos can get, in the order the Camera page shows them: as shot, the last one, then the rest.
@MainActor
struct FinishLooks {
    /// The Camera page and the finishing screen share one last look.
    private static let key = "LuttyCameraDeskLook.v1"

    private(set) var all = [DeskLook.none]
    /// The look the last visit ended with, which has its own place in the row.
    private(set) var lastID: String?

    init() {}

    init(_ workspace: Workspace, defaults: UserDefaults?) {
        // The bundled example styles repeat two of the stock ones.
        let stock = Set(workspace.stockStyles.map(\.title)), bundle = Bundle.main.bundlePath
        let own = workspace.looks.filter { look in
            look.suggestedRole != "input"
                && !(stock.contains(look.title) && workspace.styleToken(look)?.hasPrefix(bundle) == true)
        }
        var list = (own + workspace.stockStyles).compactMap { cube in
            workspace.styleToken(cube).map {
                DeskLook(id: $0, title: cube.kind != .stock && stock.contains(cube.title) ? "\(cube.title) · Yours" : cube.title, cube: cube)
            }
        }
        let last = defaults?.string(forKey: Self.key)
        lastID = list.contains { $0.id == last } ? last : nil
        if let index = list.firstIndex(where: { $0.id == lastID }) { list.insert(list.remove(at: index), at: 0) }
        all = [.none] + list
    }

    var last: DeskLook? { all.first { $0.id == lastID } }

    static func remember(_ look: DeskLook, in defaults: UserDefaults?) { defaults?.set(look.id, forKey: key) }
}

extension DeskLook {
    /// As an edit. A style that cannot be saved in a project is not in the row.
    var edit: FinishEdit.Look { .init(cube.map { ($0, id) }) }
}
