import LuttyCore
import Observation
import SwiftUI
import UIKit

/// The one screen: which item is open, what has been chosen, and what is being made.
@MainActor @Observable
final class SnapModel {
    enum Panel: String, CaseIterable, Identifiable {
        case look = "Look", shape = "Shape", trim = "Trim"
        var id: Self { self }
    }

    struct Making: Equatable {
        var isShare: Bool
        var fraction: Double?
    }

    /// The file to share, made before it is asked for.
    private struct Early {
        var edit: SnapEdit
        var folder: URL
        var task: Task<URL, any Error>
        var fraction: Double?
    }

    struct Ready: Identifiable {
        let id = UUID()
        var file: URL
        var sent: SentItem
    }

    private(set) var access: LibraryAccess
    private(set) var items: [LibraryItem] = []
    private(set) var item: LibraryItem?
    private(set) var source: SnapSource?
    private(set) var history = SnapHistory(SnapEdit())
    private(set) var picture: CGImage?
    private(set) var original: CGImage?
    private(set) var tiles: [String: CGImage] = [:]
    private(set) var sent: [SentItem] = []
    private(set) var download: Double?
    private(set) var making: Making?
    private(set) var hasLoaded = false
    var needsWelcome = false
    var panel = Panel.look
    var isShowingOriginal = false
    var problem: String?
    var notice: String?
    /// The share sheet is open while this is set.
    var ready: Ready?

    @ObservationIgnored let library: any SnapLibrary
    @ObservationIgnored private let store: SnapStore
    @ObservationIgnored private let studio = SnapStudio()
    @ObservationIgnored private let work: URL
    @ObservationIgnored private var habits = SnapHabits()
    @ObservationIgnored private var hidden: Set<String> = []
    @ObservationIgnored private var loading: Task<SentItem?, Never>?
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var drawing: Task<Void, Never>?
    @ObservationIgnored private var tiling: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var makingTask: Task<Void, Never>?
    @ObservationIgnored private var early: Early?
    /// What was being made when the owner left Snap: true for Share, false for Save.
    @ObservationIgnored private var interrupted: Bool?
    @ObservationIgnored private var wantsPicture: (edit: SnapEdit, seconds: Double?)?

    var edit: SnapEdit { history.edit }
    var canMake: Bool { source != nil && making == nil }
    var panels: [Panel] { source?.isVideo == true ? Panel.allCases : [.look, .shape] }

    init(library: any SnapLibrary, folder: URL, work: URL) {
        self.library = library
        self.work = work
        store = SnapStore(folder: folder)
        access = library.access()
    }

    // MARK: Start

    /// `opensNewest` is the Action button: always the newest item. Otherwise an item left in the last hour comes back.
    func start(opensNewest: Bool = false) async {
        // The Action button and the screen may both ask at launch. The first one loads for both.
        let loading = loading ?? Task { await load() }
        self.loading = loading
        let draft = await loading.value
        if !opensNewest, item == nil, let draft, let found = await library.item(draft.photo), item == nil {
            open(found, edit: draft.edit)
        }
        access = library.access()
        await refresh()
        if let newest = items.first, item == nil || (opensNewest && item != newest && making == nil) { open(newest) }
    }

    /// Returns what was left unfinished in the last hour, once.
    private func load() async -> SentItem? {
        // Copies from an earlier launch are never needed again.
        try? FileManager.default.removeItem(at: work)
        let saved = await store.load()
        (habits, sent, hidden, needsWelcome) = (saved.habits, saved.sent, Set(saved.saved), !saved.hasSeenWelcome)
        hasLoaded = true
        return saved.draft.flatMap { Date.now.timeIntervalSince($0.date) < 3_600 ? $0 : nil }
    }

    func allowPhotos() async {
        access = await library.askForAccess()
        needsWelcome = false
        try? await store.finishWelcome()
        await start()
    }

    func skipPhotos() async {
        needsWelcome = false
        try? await store.finishWelcome()
    }

    func refresh() async {
        guard access == .full || access == .limited else { return }
        items = await library.recent(limit: 30, hiding: hidden)
    }

    func watch() async {
        for await _ in library.changes() { await refresh() }
    }

    // MARK: Opening

    func open(_ next: LibraryItem, edit: SnapEdit? = nil) {
        guard making == nil else { return }
        begin(next, edit: edit) { [library, work] report in
            try await library.file(for: next, into: work.appending(path: "Open/\(UUID().uuidString)"), progress: report)
        }
    }

    /// Something from the system picker, which needs no access to Photos. It can't be made again later without its name.
    func open(picked file: URL, name: String?, isVideo: Bool) {
        guard making == nil else { return }
        begin(LibraryItem(id: name ?? "", isVideo: isVideo, date: .now), edit: nil) { _ in file }
    }

    private func begin(_ next: LibraryItem, edit: SnapEdit?,
                       file: @escaping @Sendable (@escaping @Sendable (Double) -> Void) async throws -> URL) {
        opening?.cancel()
        drawing?.cancel()
        tiling?.cancel()
        dropEarly()
        (item, source, picture, original, tiles, download, problem) = (next, nil, nil, nil, [:], nil, nil)
        history = SnapHistory(edit ?? habits.edit(isVideo: next.isVideo))
        if panel == .trim, !next.isVideo { panel = .look }
        opening = Task {
            // Something to look at while the full picture is read.
            let first = await library.thumbnail(next, side: 1_024)
            if !Task.isCancelled, picture == nil { picture = first }
            do {
                let found = try await file { value in
                    Task { @MainActor in
                        guard self.item == next, self.source == nil else { return }
                        self.download = value < 1 ? value : nil
                    }
                }
                let opened = try await studio.open(found)
                try Task.checkCancellation()
                (source, download) = (opened, nil)
                draw()
                drawTiles()
                original = try await studio.picture(opened, SnapEdit())
                makeEarly()
            } catch {
                guard !Task.isCancelled else { return }
                download = nil
                problem = error.localizedDescription
            }
        }
    }

    func open(_ sent: SentItem) async {
        guard let found = await library.item(sent.photo) else {
            problem = "The original is no longer in Photos, so this can't be made again."
            return
        }
        open(found, edit: sent.edit)
    }

    func forget(_ item: SentItem) async {
        await keep { try await $0.forget(item.id) }
        sent = await store.load().sent
    }

    // MARK: Changing

    /// `at` shows that moment of a clip, in seconds of the original.
    func change(to next: SnapEdit, isDragging: Bool = false, at seconds: Double? = nil) {
        let before = edit
        history.change(to: next, isDragging: isDragging)
        settle(from: before, at: seconds, isDragging: isDragging)
    }

    func undo() {
        let before = edit
        history.undo()
        settle(from: before)
    }

    func redo() {
        let before = edit
        history.redo()
        settle(from: before)
    }

    func step(_ step: Int) {
        let next = edit.stepped(by: step)
        change(to: next)
        UIAccessibility.post(notification: .announcement, argument: next.stockLook?.title ?? "No look")
    }

    private func settle(from before: SnapEdit, at seconds: Double? = nil, isDragging: Bool = false) {
        guard let item else { return }
        draw(at: seconds)
        if (before.strength, before.auto, before.shape, before.place) != (edit.strength, edit.auto, edit.shape, edit.place), !isDragging {
            drawTiles()
        }
        guard !isDragging else { return }
        makeEarly()
        habits.learn(edit, isVideo: item.isVideo)
        let (edit, isVideo) = (edit, item.isVideo)
        let draft = item.id.isEmpty ? nil : SentItem(photo: item.id, isVideo: isVideo, date: .now, edit: edit)
        let earlier = saving
        saving = Task {
            await earlier?.value
            await keep {
                try await $0.learn(edit, isVideo: isVideo)
                try await $0.keepDraft(draft)
            }
        }
    }

    private func keep(_ change: (SnapStore) async throws -> Void) async {
        do { try await change(store) } catch {
            problem = "Snap couldn't save its settings. \(error.localizedDescription)"
        }
    }

    // MARK: Drawing

    /// Draws the latest choice. While one picture is being made, only the newest of the later ones is kept.
    private func draw(at seconds: Double? = nil) {
        guard let source else { return }
        wantsPicture = (edit, seconds)
        guard drawing == nil || drawing?.isCancelled == true else { return }
        drawing = Task {
            defer { if !Task.isCancelled { drawing = nil } }
            while let wanted = wantsPicture, !Task.isCancelled {
                wantsPicture = nil
                do {
                    let drawn = if let seconds = wanted.seconds {
                        try await studio.frame(source, wanted.edit, at: seconds)
                    } else {
                        try await studio.picture(source, wanted.edit)
                    }
                    guard !Task.isCancelled else { return }
                    picture = drawn
                } catch {
                    guard !Task.isCancelled else { return }
                    problem = error.localizedDescription
                }
            }
        }
    }

    private func drawTiles() {
        guard let source else { return }
        tiling?.cancel()
        let edit = edit
        tiling = Task {
            // The looks nearest to the chosen one are seen first.
            let looks = SnapEdit.looks, chosen = looks.firstIndex(of: edit.stockLook) ?? 0
            for index in looks.indices.sorted(by: { abs($0 - chosen) < abs($1 - chosen) }) {
                var one = edit
                one.look = looks[index]?.rawValue
                guard let tile = try? await studio.tile(source, one), !Task.isCancelled else { return }
                tiles[one.look ?? ""] = tile
            }
        }
    }

    // MARK: Making

    func share() { make(isShare: true) }
    func save() { make(isShare: false) }
    func stop() { makingTask?.cancel() }

    /// iOS allows no drawing once the owner has left Snap, so the file is made again when they come back.
    func leave() {
        dropEarly()
        guard let making else { return }
        interrupted = making.isShare
        makingTask?.cancel()
    }

    func comeBack() async {
        await refresh()
        await makingTask?.value
        guard let isShare = interrupted else { return makeEarly() }
        interrupted = nil
        make(isShare: isShare)
    }

    /// Starts on the file as soon as the choices rest, so that Share has little or nothing left to wait for.
    private func makeEarly() {
        guard let source, making == nil, early?.edit != edit else { return }
        dropEarly()
        // A clip costs more power than a photo.
        if source.isVideo, ProcessInfo.processInfo.isLowPowerModeEnabled { return }
        let edit = edit, folder = work.appending(path: "Make/\(UUID().uuidString)")
        early = Early(edit: edit, folder: folder, task: Task(priority: .utility) { [studio] in
            try await Task.sleep(for: .milliseconds(700))
            return try await studio.make(source, edit, for: .share, into: folder) { value in
                Task { @MainActor in
                    guard self.early?.folder == folder else { return }
                    self.early?.fraction = value
                    if self.making?.isShare == true { self.making?.fraction = value }
                }
            }
        })
    }

    private func dropEarly() {
        guard let early else { return }
        self.early = nil
        early.task.cancel()
        // The export clears up after itself first.
        Task {
            _ = await early.task.result
            try? FileManager.default.removeItem(at: early.folder)
        }
    }

    private func make(isShare: Bool) {
        guard let source, let item, making == nil else { return }
        let edit = edit
        problem = nil
        notice = nil
        let started = isShare && early?.edit == edit ? early : nil
        if started == nil { dropEarly() }
        making = Making(isShare: isShare, fraction: started?.fraction)
        makingTask = Task {
            defer {
                making = nil
                makingTask = nil
            }
            let folder = work.appending(path: "Make/\(UUID().uuidString)")
            do {
                var made: URL?
                if let started {
                    made = await withTaskCancellationHandler { try? await started.task.value } onCancel: { started.task.cancel() }
                    if early?.folder == started.folder { early = nil }
                }
                try Task.checkCancellation()
                let file = if let made { made } else {
                    // Nothing was started, or it failed. This time a failure is shown.
                    try await studio.make(source, edit, for: isShare ? .share : .save, into: folder) { value in
                        Task { @MainActor in self.making?.fraction = value }
                    }
                }
                try Task.checkCancellation()
                let record = SentItem(photo: item.id, isVideo: item.isVideo, date: .now, edit: edit)
                if isShare {
                    ready = Ready(file: file, sent: record)
                } else {
                    let name = try await library.add(file, isVideo: item.isVideo)
                    try? FileManager.default.removeItem(at: folder)
                    if let name {
                        hidden.insert(name)
                        await keep { try await $0.recordSaved(name) }
                    }
                    await remember(record)
                    notice = "Saved to Photos"
                }
            } catch {
                try? FileManager.default.removeItem(at: folder)
                if Task.isCancelled || error is CancellationError { return }
                problem = "The \(item.isVideo ? "clip" : "photo") wasn't made. \(error.localizedDescription)"
            }
        }
    }

    /// iOS says only whether something was done with the file, never who got it.
    func finishSharing(_ ready: Ready, completed: Bool) async {
        self.ready = nil
        try? FileManager.default.removeItem(at: ready.file.deletingLastPathComponent())
        if completed { await remember(ready.sent) }
    }

    private func remember(_ record: SentItem) async {
        guard !record.photo.isEmpty else { return }
        var record = record
        record.origin = await library.origin(of: record.photo)
        await keep {
            try await $0.record(record)
            try await $0.keepDraft(nil)
        }
        sent = await store.load().sent
    }
}
