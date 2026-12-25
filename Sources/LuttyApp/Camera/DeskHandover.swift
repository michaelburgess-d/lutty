import Foundation
import LuttyCamera
import LuttyCore

/// **Style 42 Photos**: copies the five-star pictures that are not on this Mac yet, and then opens all of them.
///
/// Five stars given or cleared meanwhile count. A camera that goes away is waited for, and what is here already can be
/// opened without the rest.
@MainActor
final class DeskHandover: ObservableObject {
    struct Progress: Equatable {
        /// How many are on this Mac.
        var done: Int
        var total: Int
        /// The camera or iPhone went away, and the rest follows when it is back.
        var isWaiting = false
        var isPhone = false

        var title: String {
            if !isWaiting { return "Copying \(min(total, done + 1)) of \(total)" }
            return done == 0 ? (isPhone ? "Waiting for the iPhone" : "Waiting for the Camera") : "Open \(done) Now"
        }
    }

    private struct Copy {
        var file: URL
        /// Where each crop belongs, so that nothing is left to work out at the end.
        var areas: [DeskCrop: CGRect] = [:]
    }

    @Published private(set) var progress: Progress?
    weak var desk: CameraDesk?
    private var copies: [RollItem.ID: Copy] = [:]
    private var failures: [RollItem.ID: String] = [:]
    /// What the button named. Pictures given five stars since then come along.
    private var named: Set<RollItem.ID> = []
    private var opensNow = false
    private var task: Task<Void, Never>?

    func start() {
        guard progress == nil, let desk, !desk.toStyle.isEmpty else { return }
        copies = [:]
        failures = [:]
        opensNow = false
        named = Set(desk.toStyle.map(\.id))
        progress = Progress(done: 0, total: desk.toStyle.count, isPhone: desk.source == .iPhone)
        task = Task { [weak self] in await self?.run() }
    }

    /// What was copied stays, and is recognised the next time.
    func stop() {
        task?.cancel()
        task = nil
        progress = nil
    }

    /// Opens what is here while the camera is away.
    func openNow() {
        if progress?.isWaiting == true, progress?.done != 0 { opensNow = true }
    }

    private func wanted(_ desk: CameraDesk) -> [RollItem] {
        desk.roll.items.filter { (named.contains($0.id) || desk.roll.new.contains($0.id)) && desk.roll.mark($0) == .pick }
    }

    private func run() async {
        let engine = GradeEngine()
        /// Could not be reached because the camera or iPhone was away.
        var stuck: Set<RollItem.ID> = []
        var isRetryingPhone = false
        while !Task.isCancelled, let desk {
            let wanted = wanted(desk), left = wanted.filter { copies[$0.id] == nil && failures[$0.id] == nil }
            guard !left.isEmpty else { break }
            let isPhone = desk.source == .iPhone
            if !isRetryingPhone {
                show(Progress(done: wanted.count - left.count, total: wanted.count, isPhone: isPhone))
            }
            guard let item = left.first(where: { !stuck.contains($0.id) }) else {
                show(Progress(done: wanted.count { copies[$0.id] != nil }, total: wanted.count, isWaiting: true, isPhone: isPhone))
                try? await Task.sleep(for: isPhone ? .seconds(1) : .milliseconds(300))
                if opensNow { break }
                if isPhone {
                    if desk.services.photos.isPhoneAvailable() {
                        stuck = []
                        isRetryingPhone = true
                    }
                } else if !desk.isAway(item: left[0].id) {
                    stuck = []
                }
                continue
            }
            do {
                guard let source = desk.originals(item.id) else { throw CameraError.disconnected }
                guard item.canOpen else {
                    isRetryingPhone = false
                    failures[item.id] = "\(item.name) is in a RAW format Lutty cannot open. Use Import to copy the file instead."
                    continue
                }
                let files = try await source.copy(item, .all, into: DeskDelivery.importFolder(for: item.taken)) { _ in }
                isRetryingPhone = false
                guard let best = DeskDelivery.best(files) else {
                    failures[item.id] = "\(item.name) was copied, but Lutty cannot open this kind of file."
                    continue
                }
                copies[item.id] = Copy(file: best)
                await place(item, desk.recipe(for: item), engine)
            } catch {
                if Task.isCancelled { return }
                let phoneAway = (error as? PhotosError)?.isWaitingForPhone == true
                if phoneAway || await wentAway(item.id) {
                    stuck.insert(item.id)
                } else {
                    isRetryingPhone = false
                    failures[item.id] = "\(item.name) failed: \(FailureText.cameraReason(for: error, doing: isPhone ? "copy a picture from the iPhone" : "copy a picture from the camera"))"
                }
            }
        }
        await open(engine)
    }

    private func show(_ new: Progress) {
        guard new != progress else { return }
        if new.isWaiting, progress?.isWaiting != true {
            luttyAnnounce(new.isPhone ? "The iPhone is disconnected." : "The camera is disconnected.", urgent: true)
        }
        progress = new
    }

    /// The error of a pulled cable can arrive before the news that it was pulled.
    private func wentAway(_ id: RollItem.ID) async -> Bool {
        for _ in 0..<15 {
            if desk?.isAway(item: id) != false { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    private func place(_ item: RollItem, _ recipe: DeskRecipe, _ engine: GradeEngine) async {
        guard recipe.crop != .none, let copy = copies[item.id], copy.areas[recipe.crop] == nil else { return }
        copies[item.id]?.areas[recipe.crop] = try? await recipe.placed(on: copy.file, engine: engine).cropArea
    }

    private func open(_ engine: GradeEngine) async {
        guard !Task.isCancelled, let desk else { return }
        // Nothing takes the live view away from somebody who is shooting.
        while desk.screen == .shoot, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(300)) }
        let items = wanted(desk).filter { copies[$0.id] != nil }
        // The look and crop may have been changed since the first ones were copied.
        for item in items { await place(item, desk.recipe(for: item), engine) }
        await desk.waitForDelivery()
        guard !Task.isCancelled else { return }
        let imports = items.compactMap { item -> DeskDelivery.Import? in
            guard let copy = copies[item.id] else { return nil }
            var recipe = desk.recipe(for: item)
            recipe.cropArea = copy.areas[recipe.crop]
            return DeskDelivery.Import(file: copy.file, recipe: recipe)
        }
        let reasons = failures.sorted { $0.key < $1.key }.map(\.value)
        let problem = reasons.isEmpty ? nil : reasons.prefix(3).joined(separator: " ") + (reasons.count > 3 ? " And \(reasons.count - 3) more." : "")
        // Opening leaves the desk, which stops this hand-over. A cancelled task can't save or create a project.
        task = nil
        progress = nil
        let doing = "copy the pictures"
        if !imports.isEmpty {
            desk.workspace.succeeded(doing: doing)
            await desk.openForStyling(imports, ids: items.map(\.id), problem: problem)
        } else if let problem {
            desk.say(FailureText(doing: doing, reason: problem))
        }
    }
}
